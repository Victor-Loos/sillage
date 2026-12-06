#!/usr/bin/env python3
"""Measure actual offline search latency; no timings are asserted as CI tests."""
import argparse
import json
from pathlib import Path
import platform
import sqlite3
import statistics
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "engine"))
from sillage.paths import DEFAULT_DATA_DIR
from sillage.lexicon import Lexicon


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, default=DEFAULT_DATA_DIR)
    parser.add_argument("--repeat", type=int, default=5)
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if not 1 <= args.repeat <= 50:
        parser.error("--repeat doit être compris entre 1 et 50")
    cases = [("lookup", "bonjour"), ("lookup", "chevaux"), ("lookup", "irions"),
             ("prefix", "ecol"), ("prefix", "a"), ("contains", "constitution"),
             ("contains", "éco"), ("contains", "zx"), ("contains", "e"),
             ("rhyme", "amour"), ("rhyme", "pont"), ("anagram", "niche"),
             ("exact", "café"), ("suffix", "ologie"), ("pattern", "c?f*"),
             ("anagram_wildcard", "ch?t")]
    results = []
    with Lexicon(args.data_dir) as lexicon:
        if not lexicon.total_entries:
            parser.error("Le corpus doit être installé avant le benchmark")
        for mode, query in cases:
            durations = []
            count = 0
            for _ in range(args.repeat):
                started = time.perf_counter()
                value = lexicon.lookup(query) if mode == "lookup" else lexicon.search(query, mode=mode)
                durations.append(1000 * (time.perf_counter() - started))
                count = len(value["entries"] if mode == "lookup" else value["words"])
            results.append({"mode": mode, "query": query, "returned": count,
                            "first_ms": round(durations[0], 3),
                            "median_ms": round(statistics.median(durations), 3),
                            "max_ms": round(max(durations), 3)})
        report = {"entries": lexicon.total_entries, "database_bytes": lexicon.path.stat().st_size,
                  "python": platform.python_version(), "python_optimization": sys.flags.optimize,
                  "sqlite": sqlite3.sqlite_version,
                  "platform": platform.platform(), "repeat": args.repeat,
                  "cache_note": "Premier appel dans ce processus ; cache disque OS potentiellement chaud après import. Limite 30, pas un test de cache disque froid.",
                  "results": results}
    encoded = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if args.output:
        args.output.write_text(encoded, encoding="utf-8")
    sys.stdout.write(encoded)


if __name__ == "__main__":
    main()
