package main

import (
	"context"
	"crypto/subtle"
	"errors"
	"fmt"
	"log"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"
)

const (
	luxirBin       = "/usr/local/bin/luxir"
	luxirHTTPPort  = 19400
	luxirGRPCPort  = 19401
	startupTimeout = 15 * time.Second
)

func main() {
	log.SetFlags(log.LstdFlags | log.LUTC)

	keys := parseKeys(os.Getenv("LUXIR_API_KEY"))
	if len(keys) == 0 {
		log.Fatal("LUXIR_API_KEY is required (set one or more comma-separated keys)")
	}

	port := envOr("PORT", "80")
	if _, err := strconv.Atoi(port); err != nil {
		log.Fatalf("invalid PORT %q: %v", port, err)
	}

	backend := envOr("LUXIR_BACKEND", "ram")
	if backend != "ram" && backend != "fs" {
		log.Fatalf("invalid LUXIR_BACKEND %q: must be \"ram\" or \"fs\"", backend)
	}

	dataDir := envOr("LUXIR_DATA_DIR", "/tmp/luxir")
	if backend == "fs" {
		if err := os.MkdirAll(dataDir, 0o755); err != nil {
			log.Fatalf("failed to create LUXIR_DATA_DIR %q: %v", dataDir, err)
		}
	}

	maxRAM := envOr("LUXIR_MAX_RAM_MB", "512")
	if n, err := strconv.Atoi(maxRAM); err != nil || n < 0 {
		log.Fatalf("invalid LUXIR_MAX_RAM_MB %q: must be a non-negative integer", maxRAM)
	}

	logLevel := envOr("LUXIR_LOG_LEVEL", "info")

	args := []string{
		"-p", strconv.Itoa(luxirHTTPPort),
		"--server.grpc.port", strconv.Itoa(luxirGRPCPort),
		"--store.backend", backend,
		"--max-ram-mb", maxRAM,
		"--malloc-mmap-threshold", "-1",
		"--log-level", logLevel,
	}
	if backend == "fs" {
		args = append(args, "--store.data-dir", dataDir)
	}

	cmd := exec.Command(luxirBin, args...)
	cmd.Stdout = os.Stdout
	cmd.Stderr = os.Stderr
	if err := cmd.Start(); err != nil {
		log.Fatalf("failed to start luxir: %v", err)
	}

	childDone := make(chan error, 1)
	go func() {
		childDone <- cmd.Wait()
	}()

	upstreamURL, err := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", luxirHTTPPort))
	if err != nil {
		log.Fatalf("invalid upstream url: %v", err)
	}

	if err := waitForLuxir(upstreamURL.String()+"/health", childDone); err != nil {
		_ = stopChild(cmd, childDone)
		log.Fatalf("luxir failed to become ready: %v", err)
	}

	proxy := httputil.NewSingleHostReverseProxy(upstreamURL)
	proxy.FlushInterval = -1
	baseDirector := proxy.Director
	proxy.Director = func(r *http.Request) {
		baseDirector(r)
		r.Header.Del("Authorization")
		r.Header.Del("X-API-Key")
	}
	proxy.ErrorHandler = func(w http.ResponseWriter, r *http.Request, err error) {
		if errors.Is(err, context.Canceled) {
			return
		}
		log.Printf("proxy error for %s %s: %v", r.Method, r.URL.Path, err)
		writeJSON(w, http.StatusBadGateway, `{"error":"upstream_unavailable"}`)
	}

	handler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodGet && r.URL.Path == "/health" {
			proxy.ServeHTTP(w, r)
			return
		}
		if !authorized(r, keys) {
			w.Header().Set("WWW-Authenticate", `Bearer realm="luxir"`)
			writeJSON(w, http.StatusUnauthorized, `{"error":"unauthorized"}`)
			return
		}
		proxy.ServeHTTP(w, r)
	})

	srv := &http.Server{
		Addr:              "0.0.0.0:" + port,
		Handler:           handler,
		ReadHeaderTimeout: 10 * time.Second,
	}

	srvErr := make(chan error, 1)
	go func() {
		log.Printf("luxir-proxy listening on :%s (backend=%s, max_ram_mb=%s)", port, backend, maxRAM)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			srvErr <- err
		}
		close(srvErr)
	}()

	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, syscall.SIGTERM, syscall.SIGINT)

	select {
	case sig := <-sigCh:
		log.Printf("received %s, shutting down", sig)
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
		_ = stopChild(cmd, childDone)
		os.Exit(0)
	case err := <-srvErr:
		_ = stopChild(cmd, childDone)
		log.Fatalf("http server error: %v", err)
	case err := <-childDone:
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(ctx)
		log.Fatalf("luxir exited unexpectedly: %v", err)
	}
}

func waitForLuxir(healthURL string, childDone <-chan error) error {
	client := &http.Client{Timeout: 500 * time.Millisecond}
	deadline := time.Now().Add(startupTimeout)
	for time.Now().Before(deadline) {
		select {
		case err := <-childDone:
			return fmt.Errorf("process exited early: %w", err)
		default:
		}
		resp, err := client.Get(healthURL)
		if err == nil {
			_ = resp.Body.Close()
			if resp.StatusCode == http.StatusOK {
				return nil
			}
		}
		time.Sleep(100 * time.Millisecond)
	}
	return fmt.Errorf("timed out after %s waiting for %s", startupTimeout, healthURL)
}

func stopChild(cmd *exec.Cmd, childDone <-chan error) error {
	if cmd.Process == nil {
		return nil
	}
	_ = cmd.Process.Signal(syscall.SIGTERM)
	select {
	case err := <-childDone:
		return err
	case <-time.After(15 * time.Second):
		_ = cmd.Process.Kill()
		return <-childDone
	}
}

func parseKeys(raw string) []string {
	var out []string
	for _, part := range strings.Split(raw, ",") {
		if k := strings.TrimSpace(part); k != "" {
			out = append(out, k)
		}
	}
	return out
}

func authorized(r *http.Request, keys []string) bool {
	var token string
	if auth := r.Header.Get("Authorization"); len(auth) > 7 && strings.EqualFold(auth[:7], "Bearer ") {
		token = strings.TrimSpace(auth[7:])
	} else if apiKey := strings.TrimSpace(r.Header.Get("X-API-Key")); apiKey != "" {
		token = apiKey
	}
	if token == "" {
		return false
	}
	tb := []byte(token)
	for _, k := range keys {
		if subtle.ConstantTimeCompare(tb, []byte(k)) == 1 {
			return true
		}
	}
	return false
}

func envOr(key, fallback string) string {
	if v := strings.TrimSpace(os.Getenv(key)); v != "" {
		return v
	}
	return fallback
}

func writeJSON(w http.ResponseWriter, status int, body string) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_, _ = w.Write([]byte(body + "\n"))
}
