#!/bin/bash
set -euo pipefail
app_root="$(cd "$(dirname "$0")/.." && pwd -P)"
repo_root="$(cd "$app_root/../.." && pwd -P)"
cd "$repo_root"
data_home="${SILLAGE_DATA_HOME:-$(dirname "$repo_root")/sillage-data}"
data_dir="${SILLAGE_DATA_DIR:-$data_home/Resources}"
models_dir="${SILLAGE_MODELS_DIR:-$data_home/Models}"
output_dir="${SILLAGE_MACOS_OUTPUT:-$app_root/dist}"
export SILLAGE_DATA_HOME="$data_home"
corpus_verify_timeout="${SILLAGE_CORPUS_VERIFY_TIMEOUT:-600}"
model_profile="$data_dir/model-profile.json"
[[ -f "$model_profile" ]] || model_profile="$data_home/Resources/model-profile.json"
[[ -f "$model_profile" ]] || model_profile="$repo_root/resources/model-profile.json"

if [[ "$(uname -s)" != "Darwin" ]]; then
    echo "La compilation de l’interface native exige macOS et Xcode 15.3 ou ultérieur." >&2
    exit 1
fi
arch="${SILLAGE_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Architecture non prise en charge : $arch" >&2; exit 1;; esac
command -v swift >/dev/null || { echo "Installez Xcode et ses outils de ligne de commande." >&2; exit 1; }
python_bin="${SILLAGE_BUILD_PYTHON:-python3}"
command -v "$python_bin" >/dev/null || { echo "Python 3.12+ est nécessaire pendant la préparation." >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=14.0

include_model="${SILLAGE_INCLUDE_MODEL:-1}"
case "$include_model" in 0|1) ;; *) echo "SILLAGE_INCLUDE_MODEL doit valoir 0 ou 1." >&2; exit 1;; esac
include_syntax="${SILLAGE_INCLUDE_SYNTAX:-1}"
case "$include_syntax" in 0|1) ;; *) echo "SILLAGE_INCLUDE_SYNTAX doit valoir 0 ou 1." >&2; exit 1;; esac
if [[ "$arch" == "arm64" ]]; then default_syntax_profile=accurate; else default_syntax_profile=balanced; fi
syntax_profile="${SILLAGE_SYNTAX_PROFILE:-$default_syntax_profile}"
case "$syntax_profile" in accurate|balanced) ;; *) echo "SILLAGE_SYNTAX_PROFILE doit valoir accurate ou balanced." >&2; exit 1;; esac
if [[ "$include_syntax" == "1" && "$arch" == "x86_64" && "$syntax_profile" == "accurate" ]]; then
    echo "Le profil accurate épinglé exige Apple Silicon. Utilisez SILLAGE_SYNTAX_PROFILE=balanced sur Intel." >&2
    exit 1
fi
syntax_profiles=(balanced)
if [[ "$syntax_profile" == "accurate" ]]; then syntax_profiles+=(accurate); fi
llama_runtime="$data_home/tools/runtime/llama/$arch"
if [[ ! -x "$llama_runtime/bin/llama-server" && -x "$data_home/tools/runtime/llama/bin/llama-server" ]]; then
    llama_runtime="$data_home/tools/runtime/llama"
fi
if [[ "$include_model" == "1" ]]; then
    if [[ ! -f "$models_dir/model-manifest.json" || ! -f "$model_profile" ]]; then
        echo "Modèle non préparé : lancez python3 tools/prepare-model.py, ou construisez sans poids avec SILLAGE_INCLUDE_MODEL=0 apps/macos/tools/build-macos.sh." >&2
        exit 1
    fi
    if [[ ! -x "$llama_runtime/bin/llama-server" ]]; then
        echo "Le bundle avec poids exige llama.cpp Metal : lancez SILLAGE_ARCH=$arch tools/prepare-llama.sh, ou utilisez SILLAGE_INCLUDE_MODEL=0 apps/macos/tools/build-macos.sh." >&2
        exit 1
    fi
fi
if [[ -x "$llama_runtime/bin/llama-server" ]]; then
    lipo -verify_arch "$arch" "$llama_runtime/bin/llama-server" || {
        echo "Runtime llama incompatible. Relancez SILLAGE_ARCH=$arch tools/prepare-llama.sh." >&2; exit 1;
    }
    for notice in LICENSE SOURCE.txt; do
        [[ -f "$llama_runtime/$notice" ]] || { echo "Notice llama absente ($notice). Relancez SILLAGE_ARCH=$arch tools/prepare-llama.sh." >&2; exit 1; }
    done
    # Capture otool directly: a failure inside process substitution would not
    # propagate through set -e and could accept an unchecked executable.
    llama_dependencies="$(otool -arch "$arch" -L "$llama_runtime/bin/llama-server")"
    while IFS= read -r dependency; do
        case "$dependency" in /System/Library/*|/usr/lib/*) ;; *) echo "Runtime llama non autonome ($dependency). Relancez SILLAGE_ARCH=$arch tools/prepare-llama.sh." >&2; exit 1;; esac
    done < <(sed '1d; s/^[[:space:]]*//; s/ (.*$//' <<< "$llama_dependencies")
    if [[ "$include_model" == "1" ]]; then
        # The pinned llama.cpp build puts its embedded Metal sources in this
        # Mach-O section. A CPU build or one needing external kernels is refused.
        llama_sections="$(otool -arch "$arch" -l "$llama_runtime/bin/llama-server")"
        if ! grep -q '/Metal.framework/' <<< "$llama_dependencies" || ! grep -Eq 'sectname[[:space:]]+__ggml_metallib' <<< "$llama_sections"; then
            echo "Noyaux Metal embarqués absents du runtime llama. Relancez SILLAGE_ARCH=$arch tools/prepare-llama.sh, ou utilisez SILLAGE_INCLUDE_MODEL=0 apps/macos/tools/build-macos.sh." >&2
            exit 1
        fi
    fi
fi

"$python_bin" tools/prepare-engine.py --verify || {
    echo "Réparez le moteur avant l’assemblage : python3 tools/prepare-engine.py" >&2
    exit 1
}
for corpus in lexicon usage explorer; do
    case "$corpus" in lexicon) preparer=prepare-lexicon.py;; usage) preparer=prepare-usage-index.py;; explorer) preparer=prepare-lexical-explorer.py;; esac
    if [[ ! -f "$data_dir/$corpus.sqlite3" ]]; then
        echo "Corpus $corpus absent : lancez d’abord python3 tools/$preparer (préparation volumineuse)." >&2
        exit 1
    fi
done
# Fail before compilation if any index is corrupt or belongs to another lexicon.
"$python_bin" tools/verify-corpora.py --data-dir "$data_dir" --timeout-per-database "$corpus_verify_timeout"
"$python_bin" apps/macos/tools/prepare-python.py --arch "$arch" --verify
if [[ "$include_syntax" == "1" ]]; then
    for prepared_profile in "${syntax_profiles[@]}"; do
        "$python_bin" tools/prepare-syntax.py --arch "$arch" --profile "$prepared_profile" --verify || {
            echo "Préparez la syntaxe : python3 tools/prepare-syntax.py --arch $arch --profile $prepared_profile" >&2
            exit 1
        }
    done
fi
swift test --package-path "$app_root"
swift build --package-path "$app_root" -c release --arch "$arch"
bin_dir="$(swift build --package-path "$app_root" -c release --arch "$arch" --show-bin-path)"
# Assemble and verify a fresh bundle. This also prevents old llama binaries or
# nested documentation directories surviving a rebuild with different options.
mkdir -p "$output_dir"
staging="$(mktemp -d "$output_dir/.Sillage-build.XXXXXX")"
cleanup_build() {
    build_status=$?
    if [[ -e "$staging/previous.app" || -L "$staging/previous.app" ]]; then
        if [[ ! -e "$output_dir/Sillage.app" && ! -L "$output_dir/Sillage.app" ]]; then
            mv "$staging/previous.app" "$output_dir/Sillage.app" || {
                echo "Restauration impossible ; l’application précédente est conservée dans $staging/previous.app" >&2
                return 1
            }
        fi
    fi
    rm -rf "$staging"
    return "$build_status"
}
trap cleanup_build EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
app="$staging/Sillage.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/Sillage" "$app/Contents/MacOS/Sillage"
cp "$app_root/Resources/Info.plist" "$app/Contents/Info.plist"
iconset="$staging/Sillage.iconset"
swift "$app_root/tools/make-icon.swift" "$iconset"
iconutil -c icns "$iconset" -o "$app/Contents/Resources/Sillage.icns"
# Only the common engine and pinned vendor are embedded. HTTP/MCP/web adapters
# are intentionally absent from the autonomous native application.
mkdir -p "$app/Contents/Resources/backend"
rsync -aL --delete --exclude '__pycache__' --exclude '*.pyc' --exclude '.DS_Store' engine/sillage/ "$app/Contents/Resources/backend/sillage/"
rsync -aL --delete --exclude '__pycache__' --exclude '*.pyc' --exclude '*.zip' --exclude '.DS_Store' engine/vendor/ "$app/Contents/Resources/backend/vendor/"
mkdir -p "$app/Contents/Resources/Resources"
rsync -aL --delete --exclude 'lexicon-source/' --exclude 'bin/' --exclude 'Syntax/' --exclude 'models/' --exclude '*.sqlite3' --exclude '*.building-*' --exclude '*.log' --exclude '.DS_Store' resources/ "$app/Contents/Resources/Resources/"
for corpus in lexicon usage explorer; do
    cp -L "$data_dir/$corpus.sqlite3" "$app/Contents/Resources/Resources/$corpus.sqlite3"
done
# Validate the materialized copies too, before signing or publishing the bundle.
"$python_bin" tools/verify-corpora.py --data-dir "$app/Contents/Resources/Resources" --timeout-per-database "$corpus_verify_timeout"
rsync -aL --delete --exclude '__pycache__' --exclude '*.pyc' --exclude '.DS_Store' "$data_home/tools/runtime/$arch/python/" "$app/Contents/Resources/python/"
if [[ "$include_syntax" == "1" ]]; then
    for prepared_profile in "${syntax_profiles[@]}"; do
        syntax_source="$data_home/.cache/syntax/models/$prepared_profile"
        if [[ "$prepared_profile" == "balanced" && ! -d "$syntax_source" && -d "$data_home/.cache/syntax/model" ]]; then
            syntax_source="$data_home/.cache/syntax/model"
        fi
        [[ -d "$syntax_source" ]] || { echo "Poids syntaxiques absents : $syntax_source" >&2; exit 1; }
        mkdir -p "$app/Contents/Resources/Resources/Syntax/models/$prepared_profile"
        rsync -aL --delete --exclude '__pycache__' --exclude '*.pyc' --exclude '.DS_Store' "$syntax_source/" "$app/Contents/Resources/Resources/Syntax/models/$prepared_profile/"
    done
    "$python_bin" - "$app/Contents/Resources/Resources/Syntax/prepared.json" "$syntax_profile" "${syntax_profiles[@]}" <<'PY'
import json
from pathlib import Path
import sys
Path(sys.argv[1]).write_text(json.dumps({"defaultProfile": sys.argv[2], "profiles": sys.argv[3:]}), encoding="utf-8")
PY
fi
# Include only the selected, verified weights. A light build can leave them
# external with SILLAGE_INCLUDE_MODEL=0; the default prepared build is offline.
if [[ "$include_model" == "1" ]]; then
    model_variant="$("$python_bin" -c 'import json,sys; print(json.load(open(sys.argv[1]))["variant"])' "$models_dir/model-manifest.json")"
    "$python_bin" tools/prepare-model.py --variant "$model_variant" --models-dir "$models_dir" --profile "$model_profile" --verify
    cp -L "$model_profile" "$app/Contents/Resources/Resources/model-profile.json"
    "$python_bin" - "$app/Contents/Resources/Models" "$models_dir" "$model_profile" <<'PY'
import json
from pathlib import Path
import shutil
import sys
profile = json.loads(Path(sys.argv[3]).read_text())
manifest = json.loads((Path(sys.argv[2]) / "model-manifest.json").read_text())
filename = profile["modelFile"]
if Path(filename).name != filename or filename not in manifest["files"]:
    raise SystemExit("Le profil et le manifeste du modèle ne correspondent pas.")
destination = Path(sys.argv[1])
destination.mkdir(parents=True, exist_ok=True)
for name in [filename, "model-manifest.json", "README.upstream.md", "LICENSE-2.0.txt", "NOTICE.txt"]:
    shutil.copy2(Path(sys.argv[2]) / name, destination / name)
PY
fi
cp LICENSE "$app/Contents/Resources/LICENSE-SILLAGE.txt"
cp COPYING "$app/Contents/Resources/COPYING"
mkdir -p "$app/Contents/Resources/documentation"
cp -R docs/. "$app/Contents/Resources/documentation/"
cp -R "$app_root/docs" "$app/Contents/Resources/documentation/macos"
find "$app/Contents/Resources/documentation" -name '.DS_Store' -delete
if [[ -x "$llama_runtime/bin/llama-server" ]]; then
    mkdir -p "$app/Contents/Resources/Resources/bin"
    rsync -aL "$llama_runtime/bin/" "$app/Contents/Resources/Resources/bin/"
    cp "$llama_runtime/LICENSE" "$app/Contents/Resources/Resources/bin/LICENSE-llama.txt"
    cp "$llama_runtime/SOURCE.txt" "$app/Contents/Resources/Resources/bin/SOURCE-llama.txt"
    if [[ -d "$llama_runtime/licenses" ]]; then
        cp -R "$llama_runtime/licenses" "$app/Contents/Resources/Resources/bin/licenses"
    fi
fi

# Sign every Mach-O executable/library, including differently named CPython
# helpers. Scripts and Metal data must not be passed to codesign.
find "$app/Contents" -type f -print0 > "$staging/bundle-files"
while IFS= read -r -d '' binary; do
    binary_kind="$(file -b "$binary")"
    if [[ "$binary_kind" == *Mach-O* ]]; then
        lipo -verify_arch "$arch" "$binary"
        codesign --force --sign - "$binary"
    fi
done < "$staging/bundle-files"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
# The smoke checks import the embedded engine. Byte code written there after the
# seal would be reported by codesign as an added resource.
env -u PYTHONHOME -u PYTHONPATH -u SILLAGE_LLAMA_SERVER -u SILLAGE_MODEL_PATH PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 "$app/Contents/Resources/python/bin/python3" "$app/Contents/Resources/backend/sillage/server.py" --data-dir "$app/Contents/Resources/Resources" --request '{"id":"bundle-smoke","op":"status","params":{}}' > "$staging/status.json"
"$python_bin" - "$staging/status.json" "$include_model" "$app/Contents/Resources/Models" <<'PY'
import json
from pathlib import Path
import sys
with open(sys.argv[1], encoding="utf-8") as source:
    response = json.load(source)
result = response.get("result", {})
if response.get("id") != "bundle-smoke" or not result.get("engine", {}).get("available") or result.get("lexicon", {}).get("entries", 0) <= 0:
    raise SystemExit(f"Validation du moteur embarqué impossible : {response}")
print("Moteur grammatical et corpus du bundle vérifiés.")
if sys.argv[2] == "1":
    rewrite = result.get("rewrite", {})
    model = Path(rewrite.get("model") or "").resolve()
    if not rewrite.get("available") or not model.is_file() or model.parent != Path(sys.argv[3]).resolve():
        raise SystemExit("Reformulation locale du bundle indisponible : " + rewrite.get("message", "modèle ou runtime absent"))
    print("Runtime et modèle embarqués détectés sans chargement des poids ; l’inférence Metal reste à tester sur le Mac cible.")
PY
if [[ "$include_syntax" == "1" ]]; then
    # Run the signed, bundled interpreter and each trained pipeline on the
    # target Mac. No fallback or download can satisfy this check.
    for prepared_profile in "${syntax_profiles[@]}"; do
        syntax_request="$("$python_bin" -c 'import json,sys; print(json.dumps({"id":"syntax-smoke","op":"syntax","params":{"text":"Le chat mange une souris.","profile":sys.argv[1]}}))' "$prepared_profile")"
        env -u PYTHONHOME -u PYTHONPATH PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 "$app/Contents/Resources/python/bin/python3" "$app/Contents/Resources/backend/sillage/server.py" --data-dir "$app/Contents/Resources/Resources" --request "$syntax_request" > "$staging/syntax-$prepared_profile.json"
        "$python_bin" - "$staging/syntax-$prepared_profile.json" "$prepared_profile" <<'PY'
import json
import sys
with open(sys.argv[1], encoding="utf-8") as source:
    response = json.load(source)
result = response.get("result", {})
if response.get("id") != "syntax-smoke" or not result.get("available") or not result.get("sentences"):
    raise SystemExit(f"Échec du profil syntaxique embarqué {sys.argv[2]} : {response}")
expected_models = {"balanced": "fr_core_news_md-3.8.0", "accurate": "fr_dep_news_trf-3.8.0"}
if result.get("engine") != "spaCy 3.8.7" or result.get("model") != expected_models[sys.argv[2]]:
    raise SystemExit(f"Le bundle a répondu avec un autre moteur ou modèle pour {sys.argv[2]} : {response}")
tokens = result["sentences"][0]["tokens"]
if not any(token.get("relation", "").lower() == "root" for token in tokens):
    raise SystemExit("L’analyse syntaxique embarquée ne contient aucune racine.")
print(f"Inférence syntaxique embarquée vérifiée : {sys.argv[2]}.")
PY
    done
fi
# Re-seal and verify the exact bundle that is about to be published: the smoke
# checks above must not leave anything behind the previous seal.
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
# Preserve the last working app until all build, signing and smoke checks pass.
if [[ -e "$output_dir/Sillage.app" || -L "$output_dir/Sillage.app" ]]; then
    mv "$output_dir/Sillage.app" "$staging/previous.app"
fi
mv "$app" "$output_dir/Sillage.app"
echo "Application prête : $output_dir/Sillage.app"
