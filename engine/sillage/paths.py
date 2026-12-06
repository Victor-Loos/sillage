"""Portable resource locations shared by the native app and server.

Source checkouts hold only small manifests and guides. Prepared corpora, models,
runtimes and preparation caches live outside Git in SILLAGE_DATA_HOME. Wheels
embed only the pinned engine and small resources; native bundles materialize
those resources into their own Contents/Resources directory.
"""
from __future__ import annotations

import os
from pathlib import Path

PACKAGE_DIR = Path(__file__).resolve().parent
ROOT = PACKAGE_DIR.parents[1]
BUNDLED = PACKAGE_DIR / '_bundled'
IS_SOURCE = PACKAGE_DIR.parent == ROOT / 'engine'
IS_NATIVE_BUNDLE = PACKAGE_DIR.parent == ROOT / 'backend'

if IS_SOURCE:
    RESOURCE_DIR = ROOT / 'resources'
    VENDOR_DIR = ROOT / 'engine/vendor'
elif IS_NATIVE_BUNDLE:
    RESOURCE_DIR = ROOT / 'Resources'
    VENDOR_DIR = ROOT / 'backend/vendor'
else:
    RESOURCE_DIR = BUNDLED / 'Resources'
    VENDOR_DIR = BUNDLED / 'vendor'

DATA_HOME = Path(os.environ.get('SILLAGE_DATA_HOME') or ROOT.parent / 'sillage-data').expanduser().resolve()
PREPARED_DATA_DIR = DATA_HOME / 'Resources'
MODELS_DIR = Path(os.environ.get('SILLAGE_MODELS_DIR') or DATA_HOME / 'Models').expanduser().resolve()
CACHE_DIR = DATA_HOME / '.cache'
RUNTIME_DIR = DATA_HOME / 'tools/runtime'
DEFAULT_DATA_DIR = Path(os.environ.get('SILLAGE_DATA_DIR') or (
    PREPARED_DATA_DIR if (IS_SOURCE or os.environ.get("SILLAGE_DATA_HOME")) and PREPARED_DATA_DIR.is_dir() else RESOURCE_DIR
)).expanduser().resolve()
