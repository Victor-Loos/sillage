#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -s)" != "Darwin" ]]; then echo "Ce script prépare la version macOS Metal de llama.cpp." >&2; exit 1; fi
command -v cmake >/dev/null || { echo "Installez CMake, par exemple avec Homebrew : brew install cmake" >&2; exit 1; }
command -v git >/dev/null
arch="${SILLAGE_ARCH:-$(uname -m)}"
case "$arch" in arm64|x86_64) ;; *) echo "Architecture non prise en charge : $arch" >&2; exit 1;; esac
commit="620d2225cc436ab0b001e3200e590e3b286ef9ab"
data_home="${SILLAGE_DATA_HOME:-$(dirname "$PWD")/sillage-data}"
source_dir="$data_home/.cache/llama.cpp"
build_dir="$source_dir/build-$arch"
runtime_dir="$data_home/tools/runtime/llama/$arch"
mkdir -p "$data_home/.cache"
if [[ ! -d "$source_dir/.git" ]]; then git clone --filter=blob:none https://github.com/ggml-org/llama.cpp.git "$source_dir"; fi
git -C "$source_dir" fetch --depth 1 origin "$commit"
git -C "$source_dir" checkout --detach "$commit"
# Embed Metal kernels and link static project libraries. HTTPS and downloadable
# web assets are unnecessary for the app's loopback-only inference endpoint.
cmake -S "$source_dir" -B "$build_dir" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DGGML_NATIVE=OFF -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_BACKEND_DL=OFF \
    -DGGML_BLAS_VENDOR=Apple -DBUILD_SHARED_LIBS=OFF \
    -DLLAMA_OPENSSL=OFF -DLLAMA_BUILD_BORINGSSL=OFF -DLLAMA_BUILD_LIBRESSL=OFF \
    -DLLAMA_BUILD_TESTS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_APP=OFF \
    -DLLAMA_BUILD_TOOLS=ON -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF
cmake --build "$build_dir" --config Release --target llama-server -j "$(sysctl -n hw.logicalcpu)"
lipo -verify_arch "$arch" "$build_dir/bin/llama-server"
# Reject external library dependencies instead of creating a bundle that only
# launches on the build machine (for example via a Homebrew OpenSSL dylib).
dependencies="$(otool -arch "$arch" -L "$build_dir/bin/llama-server")"
while IFS= read -r dependency; do
    case "$dependency" in /System/Library/*|/usr/lib/*) ;; *) echo "Dépendance non embarquée : $dependency" >&2; exit 1;; esac
done < <(sed '1d; s/^[[:space:]]*//; s/ (.*$//' <<< "$dependencies")
sections="$(otool -arch "$arch" -l "$build_dir/bin/llama-server")"
if ! grep -q '/Metal.framework/' <<< "$dependencies" || ! grep -Eq 'sectname[[:space:]]+__ggml_metallib' <<< "$sections"; then
    echo "Le moteur compilé ne contient pas les noyaux Metal embarqués attendus." >&2
    exit 1
fi
mkdir -p "$(dirname "$runtime_dir")"
staging="$(mktemp -d "$(dirname "$runtime_dir")/.prepare-$arch.XXXXXX")"
cleanup_runtime() {
    preparation_status=$?
    if [[ -e "$staging/previous" || -L "$staging/previous" ]]; then
        if [[ ! -e "$runtime_dir" && ! -L "$runtime_dir" ]]; then
            mv "$staging/previous" "$runtime_dir" || {
                echo "Restauration impossible ; le moteur précédent est conservé dans $staging/previous" >&2
                return 1
            }
        fi
    fi
    rm -rf "$staging"
    return "$preparation_status"
}
trap cleanup_runtime EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
candidate="$staging/runtime"
mkdir -p "$candidate/bin"
cp "$build_dir/bin/llama-server" "$candidate/bin/"
cp "$source_dir/LICENSE" "$candidate/LICENSE"
find "$source_dir" -type f \( -iname 'LICENSE*' -o -iname 'COPYING*' -o -iname 'NOTICE*' \) ! -path "$source_dir/.git/*" ! -path "$source_dir/build*/*" -print0 > "$staging/notices"
while IFS= read -r -d '' notice; do
    relative="${notice#"$source_dir/"}"
    mkdir -p "$candidate/licenses/$(dirname "$relative")"
    cp "$notice" "$candidate/licenses/$relative"
done < "$staging/notices"
printf '%s\n' "llama.cpp $commit" "https://github.com/ggml-org/llama.cpp" "Architecture: $arch; macOS 14+; Metal embarqué; bibliothèques statiques; HTTPS désactivé" > "$candidate/SOURCE.txt"
if [[ -e "$runtime_dir" || -L "$runtime_dir" ]]; then
    mv "$runtime_dir" "$staging/previous"
fi
mv "$candidate" "$runtime_dir"
echo "Moteur prêt : $runtime_dir/bin/llama-server"
echo "Choisissez un modèle GGUF local dans les réglages de Sillage."
