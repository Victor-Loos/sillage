# Modèle local Sillage

Le Q5 officiel de Ministral 3 8B Instruct 2512 est préparé par
`python3 tools/prepare-model.py`. Les fichiers GGUF restent hors de Git.

- `model-manifest.json` : révision, URL immuable, tailles et SHA-256 contrôlés.
- `README.upstream.md` : model card officielle conservée intégralement.
- `LICENSE-2.0.txt` : texte Apache 2.0 référencé par la model card.
- `NOTICE.txt` : notice de provenance rédigée pour Sillage.

`python3 tools/prepare-model.py --verify` contrôle l’ensemble sans réseau et
sans lancer le modèle. Voir [le profil M1](../../apps/macos/docs/MODEL-M1.md) pour les
commandes, la variante Q4 et les limites de validation. Les fichiers `*.part`
et `prepare.download` ne sont pas destinés au bundle.
