"""End-to-end HTTP contracts and protections, with the real French engine."""
from concurrent.futures import ThreadPoolExecutor

import pytest
from fastapi.testclient import TestClient

from sillage_server.http_app import MAX_BODY_BYTES, create_app


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.delenv("SILLAGE_API_TOKEN", raising=False)
    monkeypatch.delenv("SILLAGE_DATA_DIR", raising=False)
    with TestClient(create_app(tmp_path, allowed_hosts=["testserver", "localhost"])) as client:
        yield client


def test_real_analysis_and_selected_correction(client):
    text = "😀\nLes chat mange une sourie."
    response = client.post("/api/v1/analyze", json={"text": text})
    assert response.status_code == 200
    result = response.json()
    assert result["engine"]["available"] is True
    assert result["offsetEncoding"] == "utf-16"
    issue = next(i for i in result["issues"] if i["original"] == "chat")
    assert issue["start"] == 7
    response = client.post("/api/v1/apply", json={"text": text, "revision": result["revision"],
                           "corrections": [{"issueID": issue["id"], "replacement": "chats"}]})
    assert response.status_code == 200
    assert response.json()["text"].startswith("😀\nLes chats")
    assert response.json()["analysis"]["revision"] != result["revision"]


def test_stale_revision_is_conflict(client):
    result = client.post("/api/v1/analyze", json={"text": "Les chat."}).json()
    response = client.post("/api/v1/apply", json={"text": "Les chats.", "revision": result["revision"], "corrections": []})
    assert response.status_code == 409
    assert response.json()["error"]["code"] == "STALE_REVISION"


def test_automatic_correction_requires_allowlist(client):
    text = "Les chat."
    response = client.post("/api/v1/correct", json={"text": text})
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "RULES_REQUIRED"
    analysis = client.post("/api/v1/analyze", json={"text": text}).json()
    issue = next(i for i in analysis["issues"] if i["original"] == "chat")
    response = client.post("/api/v1/correct", json={"text": text, "rule_ids": [issue["ruleID"]], "max_passes": 1})
    assert response.status_code == 200
    assert response.json()["text"] == "Les chats."


@pytest.mark.parametrize("payload", [
    {"text": 42}, {"text": "secret text", "options": {"checkStyle": "false"}},
    {"text": "secret text", "options": {"language": "en"}},
    {"text": "secret text", "options": {"modelPath": "/etc/passwd"}},
    {"text": "secret text", "path": "/etc/passwd"},
    {"text": "secret text", "options": {"ignoredWords": [3]}},
])
def test_invalid_params_do_not_echo_input(client, payload):
    response = client.post("/api/v1/analyze", json=payload)
    assert response.status_code in (400, 422)
    assert "secret text" not in response.text
    assert "Traceback" not in response.text


@pytest.mark.parametrize("body", ['{"text":"x","text":"y"}', '{"text":NaN}', '{oops', b'\xff'])
def test_strict_json(client, body):
    response = client.post("/api/v1/analyze", content=body, headers={"Content-Type": "application/json"})
    assert response.status_code == 400
    assert response.json()["error"]["code"] == "INVALID_JSON"


def test_body_limit_including_chunked_transfer(client):
    response = client.post("/api/v1/analyze", content=b" " * MAX_BODY_BYTES, headers={"Content-Type": "application/json"})
    assert response.status_code == 413
    def chunks():
        yield b'{"text":"'
        yield b'a' * (MAX_BODY_BYTES // 2)
        yield b'a' * (MAX_BODY_BYTES // 2)
        yield b'"}'
    response = client.post("/api/v1/analyze", content=chunks(), headers={"Content-Type": "application/json"})
    assert response.status_code == 413


def test_media_type_and_bounds(client):
    assert client.post("/api/v1/analyze", content="text").status_code == 415
    assert client.post("/api/v1/correct", json={"text": "x", "max_passes": True}).status_code == 422
    assert client.post("/api/v1/correct", json={"text": "x", "max_passes": 4}).status_code == 422
    assert client.get("/api/v1/search", params={"query": "x", "limit": 201}).status_code == 422


def test_auth_covers_api_and_mcp_but_not_health_or_static(tmp_path):
    app = create_app(tmp_path, token="private-token", allowed_hosts=["testserver"])
    with TestClient(app) as client:
        assert client.get("/healthz").status_code == 200
        assert client.get("/").status_code == 200
        assert client.get("/static/app.js").status_code == 200
        for path in ("/api/v1/status", "/api/v1/capabilities", "/mcp"):
            assert client.get(path).status_code == 401
            assert client.get(path, headers={"Authorization": "Bearer incorrect"}).status_code == 401
        response = client.get("/api/v1/status", headers={"Authorization": "Bearer private-token"})
        assert response.status_code == 200
        assert "private-token" not in response.text


@pytest.mark.parametrize("origin", ["https://evil.example", "null", "http://testserver.evil", "http://[", "https://testserver"])
def test_cross_origin_is_rejected(client, origin):
    response = client.post("/api/v1/analyze", json={"text": "Bonjour."}, headers={"Origin": origin})
    assert response.status_code == 403


def test_same_origin_and_host_protection(client):
    assert client.post("/api/v1/analyze", json={"text": "Bonjour."}, headers={"Origin": "http://testserver"}).status_code == 200
    assert client.get("/healthz", headers={"Host": "evil.example"}).status_code == 400


def test_openapi_and_capabilities(client):
    schema = client.get("/openapi.json").json()
    assert "/api/v1/analyze" in schema["paths"]
    assert "securitySchemes" in schema["components"]
    capabilities = client.get("/api/v1/capabilities").json()
    assert capabilities["offsetEncoding"] == "utf-16"
    assert capabilities["automaticCorrectionRequiresRuleAllowlist"] is True


def test_real_conjugation_guides_and_missing_lexicon(client):
    result = client.get("/api/v1/conjugate", params={"verb": "être"})
    assert result.status_code == 200
    assert result.json()["tables"]
    guides = client.get("/api/v1/guides").json()
    assert len(guides["articles"]) > 50
    lookup = client.get("/api/v1/lookup", params={"word": "chat"})
    assert lookup.status_code == 200
    assert lookup.json()["entries"] == []
    assert client.get("/api/v1/search", params={"query": "chat"}).json()["words"] == []


def test_no_options_leak_between_concurrent_requests(client):
    def analyze(ignore):
        payload = {"text": "Les chat.", "options": {"ignoredRules": ["g3__gn_les_1m__b3_a1_1"] if ignore else []}}
        return ignore, client.post("/api/v1/analyze", json=payload).json()
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = list(pool.map(analyze, [True, False] * 5))
    for ignored, result in results:
        detected = any(i["ruleID"] == "g3__gn_les_1m__b3_a1_1" for i in result["issues"])
        assert detected is not ignored


def test_cli_refuses_nonlocal_without_token(monkeypatch):
    from sillage_server.cli import main
    monkeypatch.delenv("SILLAGE_API_TOKEN", raising=False)
    with pytest.raises(SystemExit) as error:
        main(["serve", "--host", "0.0.0.0"])
    assert error.value.code == 2


def test_static_security_headers(client):
    response = client.get("/")
    assert response.headers["X-Content-Type-Options"] == "nosniff"
    assert "frame-ancestors 'none'" in response.headers["Content-Security-Policy"]
    assert "no-store" in response.headers["Cache-Control"]


def test_custom_hostname_keeps_loopback_healthcheck(tmp_path, monkeypatch):
    monkeypatch.setenv('SILLAGE_ALLOWED_HOSTS', 'revision.example.org')
    with TestClient(create_app(tmp_path), base_url='http://127.0.0.1') as client:
        assert client.get('/healthz').status_code == 200
        assert client.get('/healthz', headers={'Host': 'revision.example.org'}).status_code == 200
        assert client.get('/healthz', headers={'Host': 'evil.example.org'}).status_code == 400


def test_invalid_mcp_envelope_never_echoes_submitted_content(client):
    marker = 'PRIVATE_TEXT_INVALID_ENVELOPE'
    response = client.post('/mcp', json={'jsonrpc':'2.0', 'id':1, 'method': {'text': marker}},
                           headers={'Accept':'application/json, text/event-stream'})
    assert response.status_code == 400
    assert marker not in response.text
    assert response.json()['error']['code'] == 'INVALID_MCP_REQUEST'


@pytest.mark.parametrize('prefix', ['/sillage', '/redaction/fr'])
def test_asgi_prefix_keeps_auth_origin_and_body_guards(tmp_path, prefix):
    app = create_app(tmp_path, token='prefix-token', allowed_hosts=['testserver'])
    authorized = {'Authorization':'Bearer prefix-token'}
    accept = {'Accept':'application/json, text/event-stream'}
    with TestClient(app, root_path=prefix) as client:
        for route in ('/api/v1/status', '/api/v1/capabilities', '/mcp'):
            assert client.get(prefix+route).status_code == 401
        assert client.post(prefix+'/api/v1/analyze', json={'text':'Les chat.'}).status_code == 401
        assert client.post(prefix+'/mcp', json={'jsonrpc':'2.0','id':1,'method':'tools/list'}, headers=accept).status_code == 401
        bad_origin = {**authorized, 'Origin':'https://evil.example'}
        assert client.post(prefix+'/api/v1/analyze', json={'text':'Les chat.'}, headers=bad_origin).status_code == 403
        assert client.post(prefix+'/mcp', json={'jsonrpc':'2.0','id':1,'method':'tools/list'}, headers={**bad_origin, **accept}).status_code == 403
        assert client.post(prefix+'/api/v1/analyze', content='{"text":"a","text":"b"}', headers={**authorized, 'Content-Type':'application/json'}).status_code == 400
        for route in ('/api/v1/analyze', '/mcp'):
            assert client.post(prefix+route, content=b' '*MAX_BODY_BYTES, headers={**authorized, **accept, 'Content-Type':'application/json'}).status_code == 413
        assert client.get(prefix+'/healthz').status_code == 200
        static = client.get(prefix+'/static/app.js')
        assert static.status_code == 200
        assert "frame-ancestors 'none'" in static.headers['Content-Security-Policy']
        result = client.post(prefix+'/api/v1/analyze', json={'text':'Les chat.'}, headers=authorized)
        assert result.status_code == 200
        assert any('chats' in i['suggestions'] for i in result.json()['issues'])
        mcp = client.post(prefix+'/mcp', json={'jsonrpc':'2.0','id':1,'method':'tools/list'}, headers={**authorized, **accept})
        assert mcp.status_code == 200
        assert 'tools' in mcp.json()['result']


def test_nested_asgi_mount_keeps_protection(tmp_path):
    from contextlib import asynccontextmanager
    from fastapi import FastAPI
    inner = create_app(tmp_path, token='mounted-token', allowed_hosts=['testserver'])
    @asynccontextmanager
    async def lifespan(app):
        async with inner.router.lifespan_context(inner):
            yield
    outer = FastAPI(lifespan=lifespan)
    outer.mount('/sillage', inner)
    with TestClient(outer) as client:
        assert client.get('/sillage/api/v1/status').status_code == 401
        assert client.post('/sillage/mcp', json={'jsonrpc':'2.0','id':1,'method':'tools/list'}, headers={'Accept':'application/json, text/event-stream'}).status_code == 401
        assert client.get('/sillage/api/v1/status', headers={'Authorization':'Bearer mounted-token'}).status_code == 200
        assert client.get('/sillage/healthz').status_code == 200


def test_invalid_lexical_wildcards_are_request_errors(client):
    response = client.get('/api/v1/search', params={'query':'???', 'mode':'anagram_wildcard'})
    assert response.status_code == 400
    assert response.json()['error']['code'] == 'INVALID_PARAMS'
    assert 'deux' in response.json()['error']['message'].lower() or '2' in response.json()['error']['message']


def test_corrupt_lexicon_remains_a_service_error(tmp_path):
    (tmp_path/'lexicon.sqlite3').write_bytes(b'not a SQLite database')
    with TestClient(create_app(tmp_path,allowed_hosts=['testserver'])) as client:
        assert client.get('/api/v1/status').json()['lexicon']['available'] is False
        response = client.get('/api/v1/search',params={'query':'chat'})
        assert response.status_code == 503
        assert response.json()['error']['code'] == 'LEXICON_UNAVAILABLE'


def test_search_budget_and_corrupt_notices_keep_distinct_errors(client, monkeypatch):
    from sillage import lexicon
    def too_broad(self, *args, **kwargs):
        raise lexicon.SearchTooBroadError('Recherche trop large : précisez le motif.')
    monkeypatch.setattr(lexicon.Lexicon,'search',too_broad)
    response = client.get('/api/v1/search',params={'query':'*','mode':'pattern'})
    assert response.status_code == 422
    assert response.json()['error']['code'] == 'SEARCH_TOO_BROAD'
    def corrupt(self, word):
        raise lexicon.LexiconUnavailableError('damaged stored payload')
    monkeypatch.setattr(lexicon.Lexicon,'lookup',corrupt)
    response = client.get('/api/v1/lookup',params={'word':'chat'})
    assert response.status_code == 503
    assert response.json()['error']['code'] == 'LEXICON_UNAVAILABLE'
    assert 'damaged stored payload' not in response.text
