#!/usr/bin/env python3
"""Bootstrap localGPT gateway config and pre-provisioned device tokens from environment variables."""
from __future__ import annotations

import os
import secrets
import sys
import time
from pathlib import Path

GATEWAY_PATH = Path("/app/server/gateway/gateway.py")
sys.path.insert(0, str(GATEWAY_PATH.parent))
import gateway


def parse_keys(raw: str) -> list[str]:
    return [k.strip() for k in raw.split(",") if k.strip()]


def main() -> None:
    upstream_raw = os.environ.get("UPSTREAM_URL", "").strip()
    if not upstream_raw:
        sys.exit("UPSTREAM_URL is required (e.g. https://ai-gateway.vercel.sh/v1 or your OpenAI-compatible model server).")

    client_keys = parse_keys(os.environ.get("LOCALGPT_CLIENT_KEYS", ""))
    if not client_keys:
        sys.exit("LOCALGPT_CLIENT_KEYS is required (comma-separated bearer tokens accepted from clients).")

    port_raw = os.environ.get("PORT", "80").strip() or "80"
    try:
        port = int(port_raw)
        if not 1 <= port <= 65535:
            raise ValueError
    except ValueError:
        sys.exit(f"Invalid PORT: {port_raw!r}")

    upstream_url = gateway.normalize_url(upstream_raw)
    upstream_key = os.environ.get("UPSTREAM_API_KEY", "").strip()
    upstream_label = os.environ.get("LOCALGPT_UPSTREAM_LABEL", "").strip() or "OpenAI-compatible"

    advertise_raw = os.environ.get("LOCALGPT_ADVERTISE_URL", "").strip()
    if not advertise_raw:
        vercel_url = os.environ.get("VERCEL_URL", "").strip()
        advertise_raw = f"https://{vercel_url}" if vercel_url else "https://localhost"
    advertise = gateway.normalize_url(advertise_raw)

    services: dict[str, str] = {}
    for svc in gateway.SERVICES:
        val = os.environ.get(f"LOCALGPT_SVC_{svc.upper()}_URL", "").strip()
        if val:
            services[svc] = gateway.normalize_url(val)

    home = Path(os.environ.get("LOCALGPT_HOME", "/tmp/localgpt-gateway"))
    now = int(time.time())

    cfg = {
        "version": gateway.VERSION,
        "port": port,
        "bind": "0.0.0.0",
        "advertise": advertise,
        "trusted_http": os.environ.get("LOCALGPT_TRUST_HTTP", "").strip().lower() in ("1", "true", "yes"),
        "upstream": {
            "url": upstream_url,
            "key": upstream_key,
            "label": upstream_label,
        },
        "services": services,
        "admin_token": os.environ.get("LOCALGPT_ADMIN_TOKEN", "").strip() or secrets.token_hex(24),
    }

    devices = [
        {
            "id": f"{i:012x}",
            "name": f"env-client-{i}",
            "token_sha256": gateway.sha(key),
            "created": now,
            "last_seen": now,
        }
        for i, key in enumerate(client_keys, start=1)
    ]

    gateway.write_private(home / "config.json", cfg)
    gateway.write_private(home / "devices.json", devices)

    os.environ["LOCALGPT_HOME"] = str(home)
    os.execv(sys.executable, [sys.executable, str(GATEWAY_PATH), "serve"])


if __name__ == "__main__":
    main()
