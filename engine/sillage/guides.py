"""Original French language guides, searchable offline with literal queries."""
from __future__ import annotations

from functools import lru_cache
import json
from pathlib import Path
import re

from .lexicon import DEFAULT_DATA_DIR, normalize
from .paths import RESOURCE_DIR

_FIELDS = ("id", "title", "category", "summary", "body", "examples")


@lru_cache(maxsize=4)
def _load(path: str):
    document = json.loads(Path(path).read_text(encoding="utf-8"))
    articles = document["articles"]
    ids = set()
    indexed = []
    for article in articles:
        if article["id"] in ids:
            raise ValueError("Identifiant de guide dupliqué : " + article["id"])
        ids.add(article["id"])
        title = normalize(article["title"])
        text = normalize(" ".join([article["id"], article["title"], article["category"],
                                   article["summary"], article["body"],
                                   *article["examples"], *article.get("keywords", [])]))
        indexed.append((article, title, text))
    return indexed


def guides(query: str | None = None, data_dir=None) -> dict:
    """Return CONTRACT articles; all query terms must occur, accents ignored.

    Querying a guide ID returns that guide, so issue.guideID can be resolved
    without an additional protocol operation. Ranking favors title matches.
    """
    if query is not None and not isinstance(query, str):
        raise ValueError("La recherche de guides doit être une chaîne")
    if query is not None and len(query) > 512:
        raise ValueError("Recherche de guides limitée à 512 caractères")
    path = Path(data_dir or DEFAULT_DATA_DIR) / "guides-fr.json"
    # The guides ship with the code even if the user keeps the large DB elsewhere.
    if not path.is_file():
        path = RESOURCE_DIR / "guides-fr.json"
    indexed = _load(str(path.resolve()))
    normal = normalize(query or "")
    exact = [a for a, _, _ in indexed if normal == normalize(a["id"]) or normal in a.get("aliases", [])]
    if exact:
        selected = exact
    else:
        terms = re.findall(r"[^\W_]+", normal, re.UNICODE)
        if normal and not terms:
            return {"articles": []}
        matches = [(a, sum(t in title for t in terms)) for a, title, text in indexed
                   if all(t in text for t in terms)]
        selected = [a for a, _ in sorted(matches, key=lambda item: -item[1])]
    # Return independent values: callers cannot mutate cached guide content.
    return {"articles": [json.loads(json.dumps({k: a[k] for k in _FIELDS}, ensure_ascii=False)) for a in selected]}


def get_guides(query: str | None = None, data_dir=None) -> dict:
    return guides(query, data_dir)
