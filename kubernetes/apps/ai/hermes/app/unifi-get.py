#!/usr/bin/env python3
"""Read-only UniFi controller query helper for Hermes agents.

Reads UNIFI_URL (falling back to UP_UNIFI_DEFAULT_URL) and UNIFI_API_KEY from
the environment, sends X-API-Key + Accept: application/json over GET only, and
rejects non-JSON / HTML fallback responses.
"""

from __future__ import annotations

import argparse
import json
import os
import posixpath
import ssl
import sys
import urllib.error
import urllib.parse
import urllib.request

ALIASES: dict[str, str] = {
    "sites": "/proxy/network/integration/v1/sites",
    "health": "/proxy/network/api/s/default/stat/health",
    "devices": "/proxy/network/api/s/default/stat/device",
    "clients": "/proxy/network/api/s/default/stat/sta",
    "networks": "/proxy/network/api/s/default/rest/networkconf",
    "wlans": "/proxy/network/api/s/default/rest/wlanconf",
    "port-forwards": "/proxy/network/api/s/default/rest/portforward",
    "mgmt": "/proxy/network/api/s/default/get/setting/mgmt",
    "ips": "/proxy/network/api/s/default/get/setting/ips",
    "topology": "/proxy/network/v2/api/site/default/topology",
    "firewall-zones": "/proxy/network/v2/api/site/default/firewall/zone",
    "firewall-policies": "/proxy/network/v2/api/site/default/firewall-policies",
    "traffic-rules": "/proxy/network/v2/api/site/default/trafficrules",
}

ALLOWED_PREFIX = "/proxy/network/"


def resolve_target(target: str) -> str:
    """Resolve an alias or validate an explicit /proxy/network/... path."""
    if target in ALIASES:
        return ALIASES[target]

    if any(ch.isspace() for ch in target):
        raise ValueError("Target path must not contain whitespace")

    parsed = urllib.parse.urlsplit(target)
    if parsed.scheme or parsed.netloc:
        raise ValueError("Pass an alias or a /proxy/network/... path, not a full URL")

    raw_path = parsed.path
    if not raw_path.startswith("/"):
        raise ValueError(
            f"Unknown alias {target!r}. Run 'unifi-get list' or pass a /proxy/network/... path"
        )

    decoded = urllib.parse.unquote(raw_path)
    normalized = posixpath.normpath(decoded)
    if raw_path.endswith("/") and not normalized.endswith("/"):
        normalized += "/"
    if not normalized.startswith(ALLOWED_PREFIX):
        raise ValueError(f"Path must stay under {ALLOWED_PREFIX}")

    # Re-check raw path segments as well to reject encoded traversal tricks.
    if ".." in raw_path.split("/") or ".." in decoded.split("/"):
        raise ValueError("Path traversal ('..') is not allowed")

    if parsed.query:
        return f"{raw_path}?{parsed.query}"
    return raw_path


def get_base_url() -> str:
    base = (os.environ.get("UNIFI_URL") or os.environ.get("UP_UNIFI_DEFAULT_URL") or "").strip()
    if not base:
        raise RuntimeError("UNIFI_URL environment variable is not set")
    parsed = urllib.parse.urlsplit(base)
    if parsed.scheme not in ("http", "https") or not parsed.netloc:
        raise RuntimeError("UNIFI_URL must be a valid http(s) URL")
    return base.rstrip("/")


def get_api_key() -> str:
    key = os.environ.get("UNIFI_API_KEY", "").strip()
    if not key:
        raise RuntimeError("UNIFI_API_KEY environment variable is not set")
    return key


def make_ssl_context(verify_tls: bool) -> ssl.SSLContext:
    if verify_tls:
        return ssl.create_default_context()
    ctx = ssl.create_default_context()
    ctx.check_hostname = False
    ctx.verify_mode = ssl.CERT_NONE
    return ctx


def fetch_json(base_url: str, path: str, api_key: str, *, verify_tls: bool, timeout: float) -> object:
    url = f"{base_url}{path}"
    req = urllib.request.Request(
        url,
        method="GET",
        headers={
            "X-API-Key": api_key,
            "Accept": "application/json",
        },
    )
    ctx = make_ssl_context(verify_tls) if base_url.startswith("https://") else None
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=ctx) as resp:
            content_type = (resp.headers.get("Content-Type") or "").lower()
            raw = resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as exc:
        raise RuntimeError(f"UniFi API returned HTTP {exc.code} for {path}") from None
    except urllib.error.URLError as exc:
        raise RuntimeError(f"Failed to reach UniFi controller for {path}: {exc.reason}") from None

    stripped = raw.lstrip()
    if "text/html" in content_type or stripped.lower().startswith(("<!doctype", "<html")):
        raise RuntimeError(
            f"UniFi controller returned HTML instead of JSON for {path} (check endpoint/auth)"
        )

    try:
        return json.loads(raw)
    except json.JSONDecodeError as exc:
        raise RuntimeError(f"UniFi controller returned invalid JSON for {path}: {exc.msg}") from None


def check_tls(base_url: str, api_key: str, *, timeout: float) -> dict[str, object]:
    path = ALIASES["sites"]
    if not base_url.startswith("https://"):
        return {"trusted_tls": False, "path": path, "error": "Controller URL is not HTTPS"}
    req = urllib.request.Request(
        f"{base_url}{path}",
        method="GET",
        headers={"X-API-Key": api_key, "Accept": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=make_ssl_context(True)) as resp:
            return {"trusted_tls": True, "http_status": resp.status, "path": path}
    except urllib.error.HTTPError as exc:
        return {"trusted_tls": True, "http_status": exc.code, "path": path}
    except urllib.error.URLError as exc:
        return {"trusted_tls": False, "path": path, "error": str(exc.reason)}


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="unifi-get",
        description="Read-only GET query helper for the UniFi Network controller.",
    )
    parser.add_argument(
        "target",
        help="Endpoint alias (run 'unifi-get list'), 'check-tls', or a /proxy/network/... path",
    )
    parser.add_argument(
        "--verify-tls",
        action="store_true",
        help="Require a trusted TLS certificate instead of allowing the internal self-signed cert",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=15.0,
        help="HTTP request timeout in seconds (default: 15)",
    )
    parser.add_argument(
        "--pretty",
        action="store_true",
        help="Pretty-print JSON output",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    indent = 2 if args.pretty else None

    if args.target == "list":
        print(json.dumps(ALIASES, indent=indent or 2, sort_keys=True))
        return 0

    try:
        base_url = get_base_url()
        api_key = get_api_key()
        if args.target == "check-tls":
            result = check_tls(base_url, api_key, timeout=args.timeout)
            print(json.dumps(result, indent=indent))
            return 0
        path = resolve_target(args.target)
        data = fetch_json(
            base_url,
            path,
            api_key,
            verify_tls=args.verify_tls,
            timeout=args.timeout,
        )
    except (ValueError, RuntimeError) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1

    print(json.dumps(data, indent=indent))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
