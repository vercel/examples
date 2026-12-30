package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"syscall"
)

type keyEntry struct {
	User  string `json:"user"`
	Agent string `json:"agent,omitempty"`
}

type keysFile struct {
	Keys map[string]json.RawMessage `json:"keys"`
}

func envOr(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func anyEnvSet(keys ...string) bool {
	for _, k := range keys {
		if strings.TrimSpace(os.Getenv(k)) != "" {
			return true
		}
	}
	return false
}

func setEnvIfEmpty(env map[string]string, key, value string) {
	if strings.TrimSpace(env[key]) == "" && value != "" {
		env[key] = value
	}
}

func main() {
	env := make(map[string]string)
	for _, kv := range os.Environ() {
		if k, v, ok := strings.Cut(kv, "="); ok {
			env[k] = v
		}
	}

	root := envOr("SHMEM_ROOT", "/tmp/shmem")
	if err := os.MkdirAll(root, 0o700); err != nil {
		fmt.Fprintf(os.Stderr, "shmem-entrypoint: cannot create SHMEM_ROOT %q: %v\n", root, err)
		os.Exit(1)
	}
	env["SHMEM_ROOT"] = root

	keysPath := filepath.Join(root, "keys.json")
	keysJSON := strings.TrimSpace(os.Getenv("SHMEM_KEYS_JSON"))
	clientToken := strings.TrimSpace(os.Getenv("SHMEM_CLIENT_TOKEN"))
	oauthIssuer := strings.TrimSpace(os.Getenv("SHMEM_OAUTH_ISSUER"))

	switch {
	case keysJSON != "":
		var parsed keysFile
		if err := json.Unmarshal([]byte(keysJSON), &parsed); err != nil || len(parsed.Keys) == 0 {
			fmt.Fprintf(os.Stderr, "shmem-entrypoint: SHMEM_KEYS_JSON must be valid JSON with a non-empty \"keys\" object\n")
			os.Exit(1)
		}
		if err := os.WriteFile(keysPath, []byte(keysJSON), 0o600); err != nil {
			fmt.Fprintf(os.Stderr, "shmem-entrypoint: cannot write %s: %v\n", keysPath, err)
			os.Exit(1)
		}
	case clientToken != "":
		payload := struct {
			Keys map[string]keyEntry `json:"keys"`
		}{
			Keys: map[string]keyEntry{
				clientToken: {
					User:  envOr("SHMEM_CLIENT_USER", "agent@vercel"),
					Agent: envOr("SHMEM_CLIENT_AGENT", "mcp-client"),
				},
			},
		}
		raw, err := json.Marshal(payload)
		if err != nil {
			fmt.Fprintf(os.Stderr, "shmem-entrypoint: cannot encode keys.json: %v\n", err)
			os.Exit(1)
		}
		if err := os.WriteFile(keysPath, raw, 0o600); err != nil {
			fmt.Fprintf(os.Stderr, "shmem-entrypoint: cannot write %s: %v\n", keysPath, err)
			os.Exit(1)
		}
	case oauthIssuer != "":
		// OIDC auth is configured via SHMEM_OAUTH_ISSUER.
	default:
		fmt.Fprintln(os.Stderr, "shmem-entrypoint: authentication required; set SHMEM_CLIENT_TOKEN, SHMEM_KEYS_JSON, or SHMEM_OAUTH_ISSUER")
		os.Exit(1)
	}

	// Default public domain from Vercel deployment metadata when unset.
	if strings.TrimSpace(env["SHMEM_SERVER_DOMAIN"]) == "" {
		domain := envOr("VERCEL_PROJECT_PRODUCTION_URL", os.Getenv("VERCEL_URL"))
		domain = strings.TrimPrefix(domain, "https://")
		domain = strings.TrimPrefix(domain, "http://")
		domain = strings.TrimRight(domain, "/")
		if domain != "" {
			env["SHMEM_SERVER_DOMAIN"] = domain
		}
	}

	// Route QA synthesis through Vercel AI Gateway automatically when
	// AI_GATEWAY_API_KEY is supplied without another explicit provider key.
	if gwKey := strings.TrimSpace(os.Getenv("AI_GATEWAY_API_KEY")); gwKey != "" &&
		!anyEnvSet(
			"SHMEM_PROVIDER",
			"SHMEM_QA_PROVIDER",
			"OPENAI_API_KEY",
			"SHMEM_OPENAI_API_KEY",
			"ANTHROPIC_API_KEY",
			"SHMEM_ANTHROPIC_KEY",
			"GEMINI_API_KEY",
			"SHMEM_GEMINI_API_KEY",
			"OPENROUTER_API_KEY",
			"SHMEM_OPENROUTER_API_KEY",
		) {
		env["SHMEM_PROVIDER"] = "openai"
		setEnvIfEmpty(env, "SHMEM_OPENAI_BASE_URL", "https://ai-gateway.vercel.sh/v1")
		env["OPENAI_API_KEY"] = gwKey
		if !anyEnvSet("SHMEM_MODEL", "SHMEM_QA_MODEL") {
			env["SHMEM_MODEL"] = "anthropic/claude-sonnet-5"
		}
	}

	// Keep cold starts fast by disabling background Hugging Face model downloads
	// unless the operator explicitly configures an embedding model.
	setEnvIfEmpty(env, "SHMEM_EMBED_MODEL", "off")
	setEnvIfEmpty(env, "SHMEM_EMBED_DOWNLOAD", "off")

	// Fit cleanly inside Vercel Container Runtime's 30s SIGTERM grace period.
	setEnvIfEmpty(env, "SHMEM_SHUTDOWN_DRAIN", "0s")
	setEnvIfEmpty(env, "SHMEM_SHUTDOWN_TIMEOUT", "20s")

	port := envOr("PORT", "80")
	pnum, err := strconv.Atoi(port)
	if err != nil || pnum < 1 || pnum > 65535 {
		fmt.Fprintf(os.Stderr, "shmem-entrypoint: invalid PORT %q\n", port)
		os.Exit(1)
	}

	// Remove helper-only secrets from the child process environment.
	delete(env, "SHMEM_KEYS_JSON")
	delete(env, "SHMEM_CLIENT_TOKEN")

	environ := make([]string, 0, len(env))
	for k, v := range env {
		environ = append(environ, k+"="+v)
	}

	bin := "/usr/local/bin/shmem-mcp"
	args := []string{
		"shmem-mcp",
		"--transport", "streamable-http",
		"--host", "0.0.0.0",
		"--port", port,
	}
	if err := syscall.Exec(bin, args, environ); err != nil {
		fmt.Fprintf(os.Stderr, "shmem-entrypoint: exec %s failed: %v\n", bin, err)
		os.Exit(1)
	}
}
