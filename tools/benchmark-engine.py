#!/usr/bin/env python3
"""Reproduce local backend costs without downloads, model inference or timing assertions.

Run the same command before and after a change; compare result_sha256 as well as
latency. Inputs are fixed synthetic French or public corpus words, never documents.
"""
from __future__ import annotations

import argparse
import hashlib
import io
import json
from pathlib import Path
import platform
import resource
import sqlite3
import statistics
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import DEFAULT_DATA_DIR
from sillage import analysis
from sillage.lexicon import Lexicon
from sillage.lexical_details import lexical_details
from sillage.lexical_explorer import LexicalExplorer
from sillage.guides import guides
from sillage.server import _write_response


def digest(value):
    return hashlib.sha256(json.dumps(value, ensure_ascii=True, sort_keys=True,
                                     separators=(",", ":")).encode()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR)
    parser.add_argument("--repeat", type=int, default=3)
    parser.add_argument("--group", action="append", choices=("analysis", "revision", "storage", "details", "explorer", "guides", "serialization"))
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not 1 <= args.repeat <= 20:
        parser.error("--repeat : 1 à 20")
    groups = set(args.group or ("analysis", "revision", "details", "explorer", "guides", "serialization"))
    results = []

    def measure(case, operation, **dimensions):
        durations = []
        signatures, outcomes = [], []
        for _ in range(args.repeat):
            started = time.perf_counter()
            value = operation()
            durations.append(1000 * (time.perf_counter() - started))
            signatures.append(digest(value))
            outcomes.append(value.get("error", "ok") if isinstance(value, dict) else "ok")
        row = {"case": case, **dimensions, "first_ms": round(durations[0], 3),
               "median_ms": round(statistics.median(durations), 3), "max_ms": round(max(durations), 3),
               "result_sha256": signatures[-1], "stable_results": len(set(signatures)) == 1,
               "outcomes": outcomes}
        if case == "morphology_storage":
            row["retained_after_each_request"] = value
        results.append(row)
        print(json.dumps(row, ensure_ascii=False), file=sys.stderr, flush=True)

    if groups & {"analysis", "revision", "storage"}:
        engine = analysis.get_engine()  # Cold engine load is excluded and identified below.
        if engine.checker is None:
            parser.error("Grammalecte embarqué requis")
        options = analysis.validate_options(None)
        if "revision" in groups:
            for size in (20_000, 200_000):
                phrase = "La note est rédigée par Léa. "
                text = (phrase * (size // len(phrase) + 1))[:size]
                offsets = analysis.utf16_offsets(text)
                measure(f"revision_passives_{size}", lambda: analysis._revision_findings(text, offsets, engine, options),
                        characters=len(text), utf16_units=offsets[-1])
        if "analysis" in groups:
            for repeats in (10, 100, 1000):
                text = "Les enfants jouent dans le jardin. La note est rédigée par Léa.\n" * repeats
                measure(f"analyze_clean_{repeats}", lambda: analysis.analyze(text), characters=len(text), paragraphs=repeats)
            text = "Une sourris passe dans le jardin.\n" * 100
            measure("analyze_repeated_misspelling", lambda: analysis.analyze(text), characters=len(text), occurrences=100)
            measure("analyze_ignored_spelling", lambda: analysis.analyze(text, {"ignoredRules": ["GRAMMALECTE_SPELLING"]}),
                    characters=len(text), occurrences=100, ignoredRules=["GRAMMALECTE_SPELLING"])
        if "storage" in groups:
            texts = []
            for batch in range(4):
                words = ["termetest" + "".join(chr(97 + n // (26 ** p) % 26) for p in range(4))
                         for n in range(batch * 3000, (batch + 1) * 3000)]
                texts.append("\n".join("La note est " + word + " par Léa." for word in words))

            def storage():
                checker = engine.checker.oSpellChecker
                checker.clearStorage()
                counts = []
                for text in texts:
                    analysis._revision_findings(text, analysis.utf16_offsets(text), engine, options)
                    counts.append({"morphologies": len(checker._dMorphologies), "lemmas": len(checker._dLemmas)})
                return counts

            measure("morphology_storage", storage, characters_per_request=len(texts[0]), requests=4, distinct_words=12000,
                    retained_word_cap=getattr(analysis, "_MORPHOLOGY_CACHE_WORDS", None))

    if "guides" in groups:
        for query in ("", "accords", "participe passé"):
            measure(f"guides_{query or 'all'}", lambda: guides(query, data_dir=args.data_dir))

    if groups & {"details", "explorer"}:
        with Lexicon(args.data_dir) as lexicon:
            if lexicon.total_entries == 0:
                parser.error("Corpus préparé requis")
            if "details" in groups:
                for word in ("amour", "chat", "café", "le"):
                    measure(f"lexical_details_{word}", lambda: lexical_details(lexicon, word),
                            entries=lexicon.total_entries, max_examples=1000, limit=60)
            if "explorer" in groups:
                explorer = LexicalExplorer(lexicon)
                try:
                    for query, mode, filters in (("ecol", "prefix", {}), ("chat", "nearby", {}),
                                                  ("ch?t", "anagram_wildcard", {}),
                                                  ("amour", "definitions", {}),
                                                  ("", "all", {"requiredLetters": "ee", "headwordsOnly": True, "minLength": 5, "maxLength": 7})):
                        def search():
                            try:
                                return explorer.search(query, mode, filters)
                            except ValueError as error:
                                return {"error": str(error)}
                        measure(f"explorer_{mode}_{query}", search, entries=lexicon.total_entries, limit=60, filters=filters)
                    for word in ("être", "manger", "sillage"):
                        measure(f"profile_{word}", lambda: explorer.profile(word), entries=lexicon.total_entries, limit=40)
                finally:
                    explorer.close()

    if "serialization" in groups:
        # Model a real repetition finding shape at the documented analysis cap.
        text = "mot " * 50_000
        words = list(analysis.WORD_RE.finditer(text))
        repetitions, issues = analysis._repetitions(words, analysis.utf16_offsets(text), set())
        response = {"id": "benchmark", "result": {"issues": issues, "repetitions": repetitions}}
        def serialize():
            output = io.StringIO()
            _write_response(response, output)
            return output.getvalue()
        measure("jsonl_repetition_response", serialize, characters=len(text), issues=len(issues), max_response_bytes=16 * 1024 * 1024)

    report = {"platform": platform.platform(), "machine": platform.machine(), "python": platform.python_version(),
              "python_optimization": sys.flags.optimize, "sqlite": sqlite3.sqlite_version,
              "memtotal_kib": next((line.split()[1] for line in Path("/proc/meminfo").read_text().splitlines()
                                    if line.startswith("MemTotal:")), None) if Path("/proc/meminfo").is_file() else None,
              "peak_rss_host_units": resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,
              "repeat": args.repeat,
              "note": "Hôte réel seulement, aucune mesure Mac/M1. Moteur chargé avant les mesures ; caches SQLite/OS potentiellement chauds. Premier appel et médiane rapportés ; empreinte calculée hors chronométrage. RSS global au processus (Kio sous Linux, octets sous macOS).",
              "results": results}
    encoded = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    sys.stdout.write(encoded)


if __name__ == "__main__":
    main()
