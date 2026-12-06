"""Command-line entry point for Sillage HTTP and MCP stdio transports."""
from __future__ import annotations

import argparse
import ipaddress
import logging
import os
from pathlib import Path


def _loopback(host: str) -> bool:
    if host.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(host).is_loopback
    except ValueError:
        return False


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Sillage : révision du français via HTTP et MCP.")
    sub = parser.add_subparsers(dest="command", required=True)
    serve = sub.add_parser("serve", help="Démarrer l’API HTTP, l’interface web et MCP HTTP.")
    serve.add_argument("--host", default=os.getenv("SILLAGE_HOST", "127.0.0.1"))
    serve.add_argument("--port", type=int, default=int(os.getenv("SILLAGE_PORT", "8000")))
    serve.add_argument("--data-dir", type=Path, default=os.getenv("SILLAGE_DATA_DIR"))
    stdio = sub.add_parser("mcp", help="Démarrer les outils MCP sur stdin/stdout.")
    stdio.add_argument("--data-dir", type=Path, default=os.getenv("SILLAGE_DATA_DIR"))
    args = parser.parse_args(argv)
    logging.basicConfig(level=logging.WARNING, format="%(levelname)s %(name)s: %(message)s")
    if args.command == "serve":
        if not 1 <= args.port <= 65535:
            parser.error("Le port doit être compris entre 1 et 65535.")
        if not _loopback(args.host) and not os.getenv("SILLAGE_API_TOKEN", "").strip():
            parser.error("SILLAGE_API_TOKEN est requis pour écouter sur une adresse non locale.")
        from sillage_server.http_app import create_app
        import uvicorn
        # Access logs include query strings, which may contain dictionary lookups.
        # Proxy headers are accepted only from uvicorn's trusted loopback defaults.
        uvicorn.run(create_app(args.data_dir), host=args.host, port=args.port, access_log=False, log_level="warning")
    else:
        from sillage_server.mcp_app import create_mcp
        from sillage_server.service import SillageService
        service = SillageService(args.data_dir)
        try:
            create_mcp(service).run(transport="stdio")
        finally:
            service.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
