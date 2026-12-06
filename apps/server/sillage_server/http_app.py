"""HTTP API, static revision workbench and Streamable HTTP MCP transport."""
from __future__ import annotations

from contextlib import asynccontextmanager
import hmac
import json
import os
from pathlib import Path
from typing import Any, Literal
from urllib.parse import urlsplit

import anyio
from fastapi import APIRouter, FastAPI, Query, Security
from fastapi.exceptions import RequestValidationError
from fastapi.responses import FileResponse, JSONResponse
from fastapi.security import HTTPBearer
from fastapi.staticfiles import StaticFiles
from mcp.types import JSONRPCMessage
from pydantic import BaseModel, ConfigDict, Field, StrictBool, StrictInt, StrictStr
from starlette.middleware.trustedhost import TrustedHostMiddleware
from starlette._utils import get_route_path

from sillage_server.mcp_app import create_mcp
from sillage_server.service import ServiceError, SillageService

MAX_BODY_BYTES = 2_000_000
MAX_RESPONSE_BYTES = 16 * 1024 * 1024
WEB_DIR = Path(__file__).with_name("web")
DEFAULT_HOSTS = ["localhost", "127.0.0.1", "[::1]"]


def _error(code: str, message: str, status: int) -> JSONResponse:
    return JSONResponse({"error": {"code": code, "message": message}}, status_code=status)


def _unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate JSON key")
        result[key] = value
    return result


class RequestGuard:
    """Pure ASGI middleware: bounded bodies, same-origin requests, bearer auth.

    Avoid BaseHTTPMiddleware: it changes cancellation and task-group semantics
    needed by the official MCP Streamable HTTP session manager.
    """
    def __init__(self, app, token: str | None):
        self.app, self.token = app, token

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        headers = {key.decode("latin-1").lower(): value.decode("latin-1") for key, value in scope.get("headers", [])}
        # Use exactly the router's effective path: ASGI mounts/root_path retain
        # the external prefix in scope["path"]. Raw-prefix checks bypassed all
        # authentication and request limits when mounted below the domain root.
        path = get_route_path(scope)
        protected = path.startswith("/api/") or path == "/mcp" or path.startswith("/mcp/")
        if protected:
            host = headers.get("host", "")
            origin = headers.get("origin")
            if origin:
                try:
                    parsed = urlsplit(origin)
                except ValueError:
                    return await _error("ORIGIN_FORBIDDEN", "Cette origine n’est pas autorisée.", 403)(scope, receive, send)
                if (parsed.scheme not in ("http", "https") or parsed.netloc.lower() != host.lower()
                        or parsed.scheme != scope.get("scheme", "http") or parsed.path not in ("", "/")
                        or parsed.query or parsed.fragment or parsed.username is not None):
                    return await _error("ORIGIN_FORBIDDEN", "Cette origine n’est pas autorisée.", 403)(scope, receive, send)
            if self.token is not None:
                authorization = headers.get("authorization", "")
                provided = authorization[7:] if authorization.lower().startswith("bearer ") else ""
                if not provided or not hmac.compare_digest(provided.encode("utf-8"), self.token.encode("utf-8")):
                    response = _error("UNAUTHORIZED", "Un jeton Bearer valide est requis.", 401)
                    response.headers["WWW-Authenticate"] = "Bearer"
                    return await response(scope, receive, send)
            if scope["method"] in ("POST", "PUT", "PATCH"):
                if headers.get("content-type", "").split(";", 1)[0].strip().lower() != "application/json":
                    return await _error("UNSUPPORTED_MEDIA_TYPE", "Utilisez Content-Type: application/json.", 415)(scope, receive, send)
                try:
                    declared = int(headers.get("content-length", "0"))
                except ValueError:
                    return await _error("INVALID_REQUEST", "Content-Length invalide.", 400)(scope, receive, send)
                if declared < 0:
                    return await _error("INVALID_REQUEST", "Content-Length invalide.", 400)(scope, receive, send)
                if declared >= MAX_BODY_BYTES:
                    return await _error("REQUEST_TOO_LARGE", "La requête doit faire moins de 2 000 000 octets.", 413)(scope, receive, send)
                chunks, size = [], 0
                while True:
                    message = await receive()
                    if message["type"] == "http.disconnect":
                        return
                    chunk = message.get("body", b"")
                    size += len(chunk)
                    if size >= MAX_BODY_BYTES:
                        return await _error("REQUEST_TOO_LARGE", "La requête doit faire moins de 2 000 000 octets.", 413)(scope, receive, send)
                    chunks.append(chunk)
                    if not message.get("more_body", False):
                        break
                body = b"".join(chunks)
                try:
                    def invalid_constant(value):
                        raise ValueError("Non-finite JSON constant")
                    json.loads(body.decode("utf-8"), object_pairs_hook=_unique_pairs, parse_constant=invalid_constant)
                except (ValueError, UnicodeError, RecursionError):
                    return await _error("INVALID_JSON", "Le corps doit être un document JSON UTF-8 valide sans clé répétée.", 400)(scope, receive, send)
                if path == "/mcp" or path.startswith("/mcp/"):
                    try:
                        JSONRPCMessage.model_validate_json(body)
                    except Exception:
                        return await _error("INVALID_MCP_REQUEST", "Enveloppe JSON-RPC invalide.", 400)(scope, receive, send)
                delivered = False
                original_receive = receive

                async def replay():
                    nonlocal delivered
                    if not delivered:
                        delivered = True
                        return {"type": "http.request", "body": body, "more_body": False}
                    return await original_receive()
                receive = replay

        async def secure_send(message):
            if message["type"] == "http.response.start":
                extra = [(b"x-content-type-options", b"nosniff"), (b"referrer-policy", b"no-referrer"),
                         (b"x-frame-options", b"DENY"), (b"cache-control", b"no-store")]
                if path == "/" or path.startswith("/static/"):
                    extra.append((b"content-security-policy", b"default-src 'self'; script-src 'self'; style-src 'self'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'"))
                message = {**message, "headers": list(message.get("headers", [])) + extra}
            await send(message)
        await self.app(scope, receive, secure_send)


class Options(BaseModel):
    model_config = ConfigDict(extra="forbid")
    language: Literal["fr"] = "fr"
    reform1990: StrictBool = False
    checkStyle: StrictBool = True
    checkTypography: StrictBool = True
    ignoredWords: list[StrictStr] = Field(default_factory=list, max_length=1000)
    ignoredRules: list[StrictStr] = Field(default_factory=list, max_length=1000)


class AnalyzeRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")
    text: StrictStr = Field(max_length=200_000)
    options: Options | None = None


class Correction(BaseModel):
    model_config = ConfigDict(extra="forbid")
    issueID: StrictStr = Field(min_length=1, max_length=256)
    replacement: StrictStr = Field(max_length=200_000)


class ApplyRequest(AnalyzeRequest):
    revision: StrictStr = Field(min_length=64, max_length=64, pattern="^[a-f0-9]{64}$")
    corrections: list[Correction] = Field(max_length=1000)


class CorrectRequest(AnalyzeRequest):
    rule_ids: list[StrictStr] = Field(default_factory=list, max_length=256)
    max_passes: StrictInt = Field(default=2, ge=1, le=3)


def create_app(data_dir: str | Path | None = None, *, token: str | None = None,
               allowed_hosts: list[str] | None = None, service: SillageService | None = None) -> FastAPI:
    """Create one independent service instance and its HTTP/MCP adapters.

    SILLAGE_API_TOKEN is optional for loopback use. Non-loopback CLI serving
    requires it. Configure SILLAGE_ALLOWED_HOSTS for your reverse-proxy hostname.
    """
    service = service or SillageService(data_dir or os.getenv("SILLAGE_DATA_DIR"))
    token = token if token is not None else os.getenv("SILLAGE_API_TOKEN") or None
    configured_hosts = [value.strip() for value in os.getenv("SILLAGE_ALLOWED_HOSTS", "").split(",") if value.strip()]
    # Keep local health probes usable when only a public hostname is configured.
    hosts = allowed_hosts or list(dict.fromkeys([*DEFAULT_HOSTS, *configured_hosts]))
    mcp = create_mcp(service)
    mcp_asgi = mcp.streamable_http_app()

    @asynccontextmanager
    async def lifespan(app):
        async with mcp.session_manager.run():
            try:
                yield
            finally:
                await anyio.to_thread.run_sync(service.close)

    app = FastAPI(title="Sillage", version="1.0.0", lifespan=lifespan,
                  description="Révision du français, locale au serveur. API sans stockage de textes ; positions UTF-16. MCP disponible sur /mcp.")
    app.state.service = service
    app.state.mcp = mcp
    app.add_middleware(RequestGuard, token=token)
    app.add_middleware(TrustedHostMiddleware, allowed_hosts=hosts)

    @app.exception_handler(ServiceError)
    async def service_error(request, exc):
        return _error(exc.code, str(exc), exc.status_code)

    @app.exception_handler(RequestValidationError)
    async def validation_error(request, exc):
        # Pydantic's default payload includes the submitted input (the full text).
        fields = ", ".join(".".join(str(p) for p in error["loc"]) for error in exc.errors())
        return _error("INVALID_PARAMS", f"Paramètres invalides : {fields[:500]}.", 422)

    @app.exception_handler(Exception)
    async def internal_error(request, exc):
        return _error("INTERNAL_ERROR", "Le traitement a échoué.", 500)

    async def invoke(name: str, *args):
        result = await anyio.to_thread.run_sync(lambda: getattr(service, name)(*args))
        response = JSONResponse(result)
        if len(response.body) > MAX_RESPONSE_BYTES:
            raise ServiceError("RESPONSE_TOO_LARGE", "Le résultat dépasse 16 Mio. Précisez la recherche ou réduisez le texte.", 413)
        return response

    def options_of(body):
        return body.options.model_dump() if body.options else None

    bearer = HTTPBearer(auto_error=False)
    api = APIRouter(prefix="/api/v1", dependencies=[Security(bearer)])

    @api.post("/analyze", summary="Analyser un texte sans le modifier")
    async def analyze(body: AnalyzeRequest):
        return await invoke("analyze_text", body.text, options_of(body))

    @api.post("/apply", summary="Appliquer les suggestions sélectionnées à une révision précise")
    async def apply(body: ApplyRequest):
        return await invoke("apply_corrections", body.text, body.revision, [item.model_dump() for item in body.corrections], options_of(body))

    @api.post("/correct", summary="Corriger avec une liste explicite de règles autorisées")
    async def correct(body: CorrectRequest):
        return await invoke("correct_text", body.text, options_of(body), body.rule_ids, body.max_passes)

    @api.get("/lookup", summary="Consulter le dictionnaire local")
    async def lookup(word: str = Query(min_length=1, max_length=256)):
        return await invoke("lookup_word", word)

    @api.get("/conjugate", summary="Consulter les conjugaisons d’un verbe")
    async def conjugate(verb: str = Query(min_length=1, max_length=150)):
        return await invoke("conjugate_verb", verb)

    @api.get("/search", summary="Rechercher des mots")
    async def search(query: str = Query(max_length=256), mode: str = "prefix", limit: int = Query(default=30, ge=0, le=200)):
        return await invoke("search_words", query, mode, limit)

    @api.get("/guides", summary="Consulter les guides de langue")
    async def guides(query: str = Query(default="", max_length=256)):
        return await invoke("get_guides", query)

    @api.get("/status", summary="Vérifier les ressources disponibles")
    async def status():
        return await invoke("status")

    @api.get("/capabilities", summary="Connaître les contrats et limites du service")
    async def capabilities():
        return {"version": "1.0.0", "language": "fr", "offsetEncoding": "utf-16", "stateless": True,
                "maxTextCharacters": 200_000, "maxRequestBytesExclusive": MAX_BODY_BYTES,
                "maxCorrectionPasses": 3, "automaticCorrectionRequiresRuleAllowlist": True,
                "externalModelCalls": False, "mcp": "/mcp", "openapi": "/openapi.json"}

    app.include_router(api)

    @app.get("/healthz", include_in_schema=False)
    async def health():
        return {"status": "ok"}

    @app.get("/", include_in_schema=False)
    async def index():
        return FileResponse(WEB_DIR / "index.html")

    app.mount("/static", StaticFiles(directory=WEB_DIR, check_dir=False), name="static")
    # Mount after all HTTP routes; its own route is /mcp, avoiding /mcp/mcp.
    app.mount("/", mcp_asgi)
    return app
