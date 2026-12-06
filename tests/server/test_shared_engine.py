"""The native and network products share one engine, usable without web deps."""
import os
from pathlib import Path
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]


def test_core_runs_with_standard_library_only():
    script = """
import json, sys
from sillage import analysis, guides
from sillage.paths import VENDOR_DIR
result = analysis.analyze('Les chat dorment.')
assert result['engine']['available'], result
assert any('chats' in issue['suggestions'] for issue in result['issues'])
assert len(guides.guides()['articles']) == 78
assert not any(name.startswith(('fastapi', 'starlette', 'mcp', 'uvicorn')) for name in sys.modules)
print(json.dumps({'engine': result['engine']['name'], 'vendor': str(VENDOR_DIR)}))
"""
    env = {**os.environ, "PYTHONPATH": str(ROOT / "engine")}
    result = subprocess.run([sys.executable, "-S", "-c", script], env=env,
                            cwd=ROOT, capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stderr
    assert "Grammalecte" in result.stdout


def test_source_adapter_imports_the_single_shared_engine():
    import sillage.analysis
    import sillage_server.service
    assert Path(sillage.analysis.__file__).resolve() == ROOT / "engine/sillage/analysis.py"
    assert sillage_server.service.analysis is sillage.analysis
    assert not (ROOT / "apps/server/sillage_server/analysis.py").exists()


def test_external_corpus_location_does_not_hide_shipped_guides(tmp_path):
    env = {**os.environ, "PYTHONPATH": str(ROOT / "engine"),
           "SILLAGE_DATA_DIR": str(tmp_path), "SILLAGE_DATA_HOME": str(tmp_path / "unused")}
    script = "from sillage.guides import guides; assert len(guides()['articles']) == 78"
    result = subprocess.run([sys.executable, "-S", "-c", script], env=env,
                            cwd=ROOT, capture_output=True, text=True, timeout=30)
    assert result.returncode == 0, result.stderr
