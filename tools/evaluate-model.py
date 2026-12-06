#!/usr/bin/env python3
"""Run the original French acceptance set against a local model on the target Mac.

Literal checks are regression guards only; they do not grade semantic fidelity.
This script never uses a remote API and never downloads a runtime or weights.
"""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import platform
import sys
import time
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import DEFAULT_DATA_DIR, RUNTIME_DIR
from sillage.rewrite import LocalRewriter
from sillage.lifecycle import install_shutdown_handlers


def normalized(text):
    return unicodedata.normalize("NFC", text).casefold()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--runtime", help="Chemin local de llama-server")
    parser.add_argument("--model", help="Chemin local d’un modèle GGUF ; profil préparé sinon")
    parser.add_argument("--case", action="append", dest="cases", help="Identifiant de cas à exécuter")
    parser.add_argument("--output", type=Path, default=ROOT / "evaluation/results-local.json")
    args = parser.parse_args()
    suite = json.loads((ROOT / "evaluation/reformulation-fr.json").read_text())
    unknown = set(args.cases or []) - {case["id"] for case in suite["cases"]}
    if unknown:
        parser.error("Cas inconnus : " + ", ".join(sorted(unknown)))
    cases = [case for case in suite["cases"] if not args.cases or case["id"] in args.cases]
    if not cases:
        parser.error("Aucun cas sélectionné")
    runtime = args.runtime
    if not runtime:
        architecture = "arm64" if platform.machine() in {"arm64", "aarch64"} else "x86_64"
        candidate = RUNTIME_DIR / "llama" / architecture / "bin/llama-server"
        if candidate.is_file():
            runtime = str(candidate)
    engine = LocalRewriter(DEFAULT_DATA_DIR, runtime_path=runtime, model_path=args.model)
    report = {"createdAt": datetime.now(timezone.utc).isoformat(), "platform": platform.platform(),
              "note": suite["description"], "modelStatus": engine.status(), "cases": []}
    if not report["modelStatus"]["available"]:
        raise SystemExit(report["modelStatus"].get("message", "Moteur ou modèle absent"))
    install_shutdown_handlers()
    failures = 0
    for case in cases:
        started = time.monotonic()
        result = {"id": case["id"], "mode": case["mode"], "input": case["text"], "review": case["review"]}
        try:
            rewritten = engine.rewrite(case["text"], case["mode"])["text"]
            text = normalized(rewritten)
            result.update(output=rewritten,
                          missingLiterals=[value for value in case["required"] if normalized(value) not in text],
                          forbiddenLiterals=[value for value in case["forbidden"] if normalized(value) in text],
                          humanAssessment=None)
        except Exception as error:
            result["error"] = str(error)
        passed = not (result.get("error") or result.get("missingLiterals") or result.get("forbiddenLiterals"))
        result["automatedChecksPassed"] = passed
        failures += not passed
        result["durationSeconds"] = round(time.monotonic() - started, 2)
        report["cases"].append(result)
        print(f"{case['id']} : {result['durationSeconds']} s ; relecture humaine à effectuer", flush=True)
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary = args.output.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        temporary.replace(args.output)
    print(f"Rapport : {args.output}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
