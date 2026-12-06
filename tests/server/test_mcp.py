"""Official MCP SDK interoperability across HTTP and stdio transports."""
import json
import os
from pathlib import Path
import sys

import pytest
from fastapi.testclient import TestClient
from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client

from sillage_server.http_app import create_app


@pytest.fixture
def anyio_backend():
    return "asyncio"


def rpc(client, method, params=None, request_id=1, **headers):
    payload = {"jsonrpc": "2.0", "id": request_id, "method": method}
    if params is not None:
        payload["params"] = params
    return client.post("/mcp", json=payload,
                       headers={"Accept": "application/json, text/event-stream", **headers})


def test_mcp_http_initialize_list_call_and_errors(tmp_path):
    with TestClient(create_app(tmp_path, allowed_hosts=["testserver"])) as client:
        init = rpc(client, "initialize", {"protocolVersion": "2025-03-26", "capabilities": {},
                   "clientInfo": {"name": "sillage-tests", "version": "1"}})
        assert init.status_code == 200
        assert init.json()["result"]["serverInfo"]["name"] == "Sillage"
        tools = rpc(client, "tools/list").json()["result"]["tools"]
        names = {tool["name"] for tool in tools}
        assert names == {"analyze_text", "apply_corrections", "correct_text", "lookup_word", "conjugate_verb", "search_words", "get_guides", "server_status"}
        assert all(tool["annotations"]["openWorldHint"] is False for tool in tools)
        result = rpc(client, "tools/call", {"name": "analyze_text", "arguments": {"text": "Les chat."}}).json()["result"]
        assert result["isError"] is False
        data = result["structuredContent"]
        assert data["engine"]["available"]
        assert any(issue["original"] == "chat" for issue in data["issues"])
        invalid = rpc(client, "tools/call", {"name": "analyze_text", "arguments": {"text": {"secret": "my private text"}}}).json()["result"]
        assert invalid["isError"] is True
        assert "my private text" not in json.dumps(invalid)
        extra = rpc(client, "tools/call", {"name": "analyze_text", "arguments": {"text": "Bonjour", "path": "/etc/passwd"}}).json()["result"]
        assert extra["isError"] is True
        absent = rpc(client, "tools/call", {"name": "rewrite", "arguments": {"text": "Hello"}}).json()["result"]
        assert absent["isError"] is True


def test_mcp_auth_is_required_before_initialize(tmp_path):
    with TestClient(create_app(tmp_path, token="test-token", allowed_hosts=["testserver"])) as client:
        assert rpc(client, "tools/list").status_code == 401
        assert rpc(client, "tools/list", Authorization="Bearer test-token").status_code == 200


@pytest.mark.anyio
async def test_official_sdk_stdio_handshake_and_analysis(tmp_path):
    root = Path(__file__).resolve().parents[2]
    env = {**os.environ, "PYTHONPATH": os.pathsep.join([str(root / "engine"), str(root / "apps/server")])}
    server = StdioServerParameters(command=sys.executable,
                                  args=["-m", "sillage_server.cli", "mcp", "--data-dir", str(tmp_path)], env=env)
    async with stdio_client(server) as (read, write):
        async with ClientSession(read, write) as session:
            initialized = await session.initialize()
            assert initialized.serverInfo.name == "Sillage"
            tools = await session.list_tools()
            assert any(tool.name == "analyze_text" for tool in tools.tools)
            result = await session.call_tool("analyze_text", {"text": "😀\nLes chat."})
            assert not result.isError
            assert result.structuredContent["offsetEncoding"] == "utf-16"
            issue = next(i for i in result.structuredContent["issues"] if i["original"] == "chat")
            assert issue["start"] == 7
            applied = await session.call_tool("apply_corrections", {
                "text": "😀\nLes chat.", "revision": result.structuredContent["revision"],
                "corrections": [{"issueID": issue["id"], "replacement": "chats"}],
            })
            assert not applied.isError
            assert applied.structuredContent["text"] == "😀\nLes chats."
            invalid = await session.call_tool("apply_corrections", {
                "text": "Un autre texte.", "revision": result.structuredContent["revision"], "corrections": [],
            })
            assert invalid.isError
            assert "STALE_REVISION" in invalid.content[0].text


@pytest.mark.anyio
async def test_official_sdk_streamable_http_client(tmp_path):
    import httpx
    from mcp.client.streamable_http import streamable_http_client
    app = create_app(tmp_path, token="sdk-token", allowed_hosts=["localhost"])
    async with app.router.lifespan_context(app):
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app),
                                    headers={"Authorization": "Bearer sdk-token"}) as http:
            async with streamable_http_client("http://localhost/mcp", http_client=http) as (read, write, session_id):
                async with ClientSession(read, write) as session:
                    info = await session.initialize()
                    assert info.serverInfo.name == "Sillage"
                    result = await session.call_tool("analyze_text", {"text": "Les chat."})
                    assert not result.isError
                    assert any(issue["original"] == "chat" for issue in result.structuredContent["issues"])
                    assert session_id() is None  # Stateless transport has no sticky session.


def test_sdk_validation_and_unknown_prompts_keep_logs_private(tmp_path, caplog):
    import logging
    caplog.set_level(logging.DEBUG)
    marker = "SECRET_MARKER_BAD_ARGUMENT"
    with TestClient(create_app(tmp_path, allowed_hosts=["testserver"])) as client:
        malformed = rpc(client, "prompts/get", {"name": "revise_french", "arguments": {"text": 123, "secret": marker}})
        assert malformed.status_code == 200
        assert "error" in malformed.json()
        assert marker not in malformed.text
        unknown = rpc(client, "prompts/get", {"name": marker, "arguments": {}})
        assert "UNKNOWN_PROMPT" in unknown.text
        assert marker not in unknown.text
        invalid_argument = rpc(client, "prompts/get", {"name": "revise_french", "arguments": {"text": "Bonjour", "secret": marker}})
        assert "INVALID_PARAMS" in invalid_argument.text
        assert marker not in invalid_argument.text
        # Invalid tool names are logged by the SDK before our tool adapter runs.
        assert rpc(client, "tools/call", {"name": marker, "arguments": {}}).json()["result"]["isError"]
    assert marker not in caplog.text
    # The SDK's root logger validation warning must have been neutralized, not
    # merely hidden by WARNING/ERROR log levels or a namespace-only filter.
    root_records = [record for record in caplog.records if record.name == "root" and "mcp" in record.pathname]
    assert root_records
    assert all(record.exc_info is None and record.args == () for record in root_records)
    assert all("détails masqués" in record.getMessage() for record in root_records)


def test_stdio_malformed_requests_do_not_leak_to_real_stderr(tmp_path):
    import subprocess
    marker = "SECRET_MARKER_STDIO"
    root = Path(__file__).resolve().parents[2]
    messages = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-03-26", "capabilities": {}, "clientInfo": {"name": "tests", "version": "1"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "prompts/get", "params": {
            "name": "revise_french", "arguments": {"text": 123, "secret": marker}}},
        {"jsonrpc": "2.0", "id": 3, "method": "prompts/get", "params": {"name": marker}},
        # This malformed envelope reaches the SDK's stream-exception logger.
        {"jsonrpc": "2.0", "id": [], "method": marker},
    ]
    completed = subprocess.run(
        [sys.executable, "-m", "sillage_server.cli", "mcp", "--data-dir", str(tmp_path)],
        input="\n".join(json.dumps(message) for message in messages) + "\n",
        capture_output=True, text=True, timeout=20,
        env={**os.environ, "PYTHONPATH": os.pathsep.join([str(root / "engine"), str(root / "apps/server")])},
    )
    assert completed.returncode == 0
    assert marker not in completed.stderr
    assert marker not in completed.stdout
    assert "détails masqués" in completed.stderr
    replies = [json.loads(line) for line in completed.stdout.splitlines()]
    assert any(reply.get("id") == 2 and "error" in reply for reply in replies)


def test_stdio_closes_before_parsing_oversized_frame(tmp_path):
    import subprocess
    from sillage_server.mcp_app import MAX_REQUEST_BYTES
    root = Path(__file__).resolve().parents[2]
    marker = "SECRET_MARKER_OVERSIZED"
    frame = json.dumps({"jsonrpc": "2.0", "id": marker, "method": "tools/list", "extra": "a" * MAX_REQUEST_BYTES})
    completed = subprocess.run(
        [sys.executable, "-m", "sillage_server.cli", "mcp", "--data-dir", str(tmp_path)],
        input=frame + "\n", capture_output=True, text=True, timeout=20,
        env={**os.environ, "PYTHONPATH": os.pathsep.join([str(root / "engine"), str(root / "apps/server")])},
    )
    assert completed.returncode == 0
    assert completed.stdout == ""
    assert "hors limite" in completed.stderr
    assert marker not in completed.stderr


class HugeStatusService:
    def status(self):
        # Source is below 16 MiB, but MCP duplicates it in content and
        # structuredContent, which previously resulted in an 18 MB response.
        return {"blob": "a" * 9_000_000}

    def close(self):
        pass


def test_mcp_http_caps_full_serialized_result_including_duplicate_content(tmp_path):
    from sillage_server.mcp_app import MAX_RESPONSE_BYTES
    with TestClient(create_app(tmp_path, service=HugeStatusService(), allowed_hosts=["testserver"])) as client:
        response = rpc(client, "tools/call", {"name": "server_status", "arguments": {}})
        assert response.status_code == 200
        assert len(response.content) < MAX_RESPONSE_BYTES
        result = response.json()["result"]
        assert result["isError"] is True
        assert "RESPONSE_TOO_LARGE" in result["content"][0]["text"]
        assert "structuredContent" not in result


@pytest.mark.anyio
async def test_mcp_stdio_caps_full_serialized_result():
    root = Path(__file__).resolve().parents[2]
    script = (
        "from sillage_server.mcp_app import create_mcp\n"
        "class Service:\n"
        " def status(self): return {'blob': 'a'*9_000_000}\n"
        "create_mcp(Service()).run(transport='stdio')\n"
    )
    server = StdioServerParameters(command=sys.executable, args=["-c", script],
                                  env={**os.environ, "PYTHONPATH": os.pathsep.join([str(root / "engine"), str(root / "apps/server")])})
    async with stdio_client(server) as (read, write):
        async with ClientSession(read, write) as session:
            await session.initialize()
            result = await session.call_tool("server_status", {})
            assert result.isError
            assert "RESPONSE_TOO_LARGE" in result.content[0].text
            assert result.structuredContent is None


@pytest.mark.anyio
async def test_prompt_result_is_bounded(monkeypatch, tmp_path):
    from mcp.server.fastmcp import FastMCP
    from mcp.types import GetPromptResult, PromptMessage, TextContent
    from sillage_server.mcp_app import MAX_RESPONSE_BYTES

    async def oversized_prompt(self, name, arguments):
        return GetPromptResult(messages=[PromptMessage(role="user", content=TextContent(type="text", text="a" * MAX_RESPONSE_BYTES))])

    monkeypatch.setattr(FastMCP, "get_prompt", oversized_prompt)
    with TestClient(create_app(tmp_path, allowed_hosts=["testserver"])) as client:
        response = rpc(client, "prompts/get", {"name": "revise_french", "arguments": {"text": "Bonjour"}})
        assert response.status_code == 200
        assert "RESPONSE_TOO_LARGE" in response.text
        assert len(response.content) < MAX_RESPONSE_BYTES


def test_mcp_search_explains_invalid_query_instead_of_corpus_outage(tmp_path):
    with TestClient(create_app(tmp_path,allowed_hosts=['testserver'])) as client:
        result = rpc(client,'tools/call',{'name':'search_words','arguments':{'query':'???','mode':'anagram_wildcard'}}).json()['result']
        assert result['isError'] is True
        assert 'INVALID_PARAMS' in result['content'][0]['text']
        assert 'LEXICON_UNAVAILABLE' not in result['content'][0]['text']
    (tmp_path/'lexicon.sqlite3').write_bytes(b'not a SQLite database')
    with TestClient(create_app(tmp_path,allowed_hosts=['testserver'])) as client:
        result = rpc(client,'tools/call',{'name':'search_words','arguments':{'query':'chat'}}).json()['result']
        assert result['isError'] is True
        assert 'LEXICON_UNAVAILABLE' in result['content'][0]['text']
