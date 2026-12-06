#!/usr/bin/env python3
"""Recette reproductible des analyses locales ; aucun téléchargement ni API."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import platform
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import DEFAULT_DATA_DIR, RUNTIME_DIR
from sillage.syntax import analyze_syntax
from sillage.rewrite import LocalRewriter
from sillage.semantic_review import review_text
from sillage.lifecycle import install_shutdown_handlers


def source_ranges_valid(text, result):
    encoded = text.encode("utf-16-le")
    for sentence in result["sentences"]:
        if sentence.get("start") is None or sentence.get("length") is None:
            return False
        values = [sentence, *sentence["tokens"]]
        for value in values:
            if value.get("start") is None and value.get("length") is None:
                continue
            if value.get("start") is None or value.get("length") is None:
                return False
            start, length = value["start"], value["length"]
            if start < 0 or length < 0 or 2 * (start + length) > len(encoded):
                return False
            try:
                original = encoded[2 * start:2 * (start + length)].decode("utf-16-le")
            except UnicodeError:
                return False
            if original != value.get("text", value.get("form")):
                return False
    return True


def check_relations(result, expected):
    missing = []
    for relation in expected:
        found = False
        for sentence in result["sentences"]:
            by_id = {token["id"]: token for token in sentence["tokens"]}
            for token in sentence["tokens"]:
                head = by_id.get(token["head"], {}).get("form")
                if (token["form"] == relation["form"] and token["relation"] == relation["relation"]
                        and head == relation["head"]):
                    found = True
        if not found:
            missing.append(relation)
    return missing


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--profile", choices=["accurate", "balanced"], action="append")
    parser.add_argument("--skip-syntax", action="store_true")
    parser.add_argument("--with-meaning", action="store_true", help="Charger explicitement le modèle GGUF local pour la revue du sens")
    parser.add_argument("--runtime", help="Chemin de llama-server préparé")
    parser.add_argument("--model", help="Chemin GGUF ; profil M1 sinon")
    parser.add_argument("--context-size", type=int, choices=[1024, 2048, 4096, 8192], help="Contexte réduit pour un hôte de recette ; ne modifie pas le profil du produit")
    parser.add_argument("--case", action="append", dest="cases")
    parser.add_argument("--output", type=Path, default=ROOT / "evaluation/results-analysis.json")
    args = parser.parse_args()
    if args.skip_syntax and not args.with_meaning:
        parser.error("Choisissez au moins une analyse.")
    suite = json.loads((ROOT / "evaluation/analyse-fr.json").read_text(encoding="utf-8"))
    eligible = ([] if args.skip_syntax else suite["syntax"]) + (suite["meaning"] if args.with_meaning else [])
    unknown = set(args.cases or []) - {case["id"] for case in eligible}
    if unknown:
        parser.error("Cas inconnus ou hors de l’analyse choisie : " + ", ".join(sorted(unknown)))
    install_shutdown_handlers()
    report = {"createdAt": datetime.now(timezone.utc).isoformat(), "platform": platform.platform(),
              "note": suite["description"], "syntax": [], "meaning": [],
              "memory": "Non mesurée par cet outil ; la mémoire unifiée et les performances M1 exigent une mesure sur Mac."}
    def save():
        args.output.parent.mkdir(parents=True, exist_ok=True)
        temporary = args.output.with_suffix(".json.tmp")
        temporary.write_text(json.dumps(report, ensure_ascii=False, indent=2), encoding="utf-8")
        temporary.replace(args.output)
    executed = 0
    failures = 0
    if not args.skip_syntax:
        for profile in args.profile or ["accurate", "balanced"]:
            for case in suite["syntax"]:
                if args.cases and case["id"] not in args.cases:
                    continue
                started = time.monotonic()
                item = {"id": case["id"], "profile": profile, "input": case["text"]}
                try:
                    result = analyze_syntax(case["text"], profile=profile)
                    item.update(result=result)
                    if result["available"]:
                        item.update(missingRelations=check_relations(result, case["relations"]),
                                    sourceRangesValid=source_ranges_valid(case["text"], result))
                except Exception as error:
                    item["error"] = str(error)
                passed = (not item.get("error") and item.get("result", {}).get("available", False)
                          and item.get("sourceRangesValid", False) and not item.get("missingRelations"))
                item["automatedChecksPassed"] = bool(passed)
                failures += not passed
                item["durationSeconds"] = round(time.monotonic() - started, 3)
                report["syntax"].append(item); executed += 1; save()
                print(f"Syntaxe {profile} / {case['id']} : {item['durationSeconds']} s", flush=True)
    if args.with_meaning:
        runtime = args.runtime
        if not runtime:
            arch = "arm64" if platform.machine() in {"arm64", "aarch64"} else "x86_64"
            candidate = RUNTIME_DIR / "llama" / arch / "bin/llama-server"
            if candidate.is_file():
                runtime = str(candidate)
        engine = LocalRewriter(DEFAULT_DATA_DIR, runtime_path=runtime, model_path=args.model)
        if args.context_size:
            engine.profile = {**engine.profile, "contextSize": args.context_size, "batchSize": 32, "microBatchSize": 32}
        report["modelStatus"] = engine.status()
        report["evaluationProfile"] = engine.profile
        save()
        if not report["modelStatus"]["available"]:
            raise SystemExit(report["modelStatus"].get("message", "Runtime ou poids absents"))
        for case in suite["meaning"]:
            if args.cases and case["id"] not in args.cases:
                continue
            started = time.monotonic()
            item = {"id": case["id"], "input": case["text"], "review": case["review"], "humanAssessment": None}
            try:
                item["result"] = review_text(engine, case["text"])
            except Exception as error:
                item["error"] = str(error)
            item["automatedChecksPassed"] = "error" not in item
            failures += not item["automatedChecksPassed"]
            item["durationSeconds"] = round(time.monotonic() - started, 3)
            report["meaning"].append(item); executed += 1; save()
            print(f"Sens / {case['id']} : {item['durationSeconds']} s ; relecture humaine requise", flush=True)
    if not executed:
        parser.error("Aucun cas sélectionné.")
    print(f"Rapport : {args.output}")
    return 1 if failures else 0


if __name__ == "__main__":
    raise SystemExit(main())
