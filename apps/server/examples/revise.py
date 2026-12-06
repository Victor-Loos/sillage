#!/usr/bin/env python3
"""Analyse stdin via HTTP; only --rule authorizes modifications. No LLM calls."""
import argparse
import json
import os
import sys

import httpx


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--url', default='http://127.0.0.1:8000')
    parser.add_argument('--rule', action='append', default=[], help='ID exact de règle autorisée (répétable).')
    parser.add_argument('--max-passes', type=int, choices=(1, 2, 3), default=2)
    args = parser.parse_args()
    token = os.getenv('SILLAGE_API_TOKEN')
    headers = {'Authorization': 'Bearer ' + token} if token else {}
    text = sys.stdin.read()
    body = {'text': text, 'options': {'checkStyle': False}}
    operation = 'analyze'
    if args.rule:
        operation = 'correct'
        body.update(rule_ids=args.rule, max_passes=args.max_passes)
    try:
        with httpx.Client(timeout=120, headers=headers, follow_redirects=False) as client:
            response = client.post(args.url.rstrip('/') + '/api/v1/' + operation, json=body)
            response.raise_for_status()
            result = response.json()
    except (httpx.HTTPError, ValueError):
        print('La requête de révision a échoué ; vérifiez le serveur, le jeton et les paramètres.', file=sys.stderr)
        return 1
    print(json.dumps(result, ensure_ascii=False, indent=2), file=sys.stderr)
    sys.stdout.write(result.get('text', text))
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
