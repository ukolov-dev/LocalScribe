#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
revision=411c7c3ed6232348add92537fdfd61f7f5b6588d
archive_sha=fe65abc166974694672b07915bbbc02c486b326e80a8a37d9a9b592097ffbf6d
build_root="$root/src-tauri/target/sherpa-gigaam/$revision-$(uname -m)"
install_root="$build_root/install"
if [ ! -f "$install_root/.complete" ]; then
    mkdir -p "$build_root/source"
    archive="$build_root/source.tar.gz"
    if [ ! -f "$archive" ]; then
        curl --fail --location --retry 3 "https://codeload.github.com/ai-babai/sherpa-onnx/tar.gz/$revision" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    actual_sha="$(shasum -a 256 "$archive" | awk '{print $1}')"
    if [ "$actual_sha" != "$archive_sha" ]; then
        echo "Unexpected SHA-256 for the Sherpa source archive" >&2
        exit 1
    fi
    tar -xf "$archive" -C "$build_root/source" --strip-components=1
    cmake -S "$build_root/source" -B "$build_root/build" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
        -DSHERPA_ONNX_USE_PRE_INSTALLED_ONNXRUNTIME_IF_AVAILABLE=OFF \
        -DSHERPA_ONNX_ENABLE_TTS=OFF -DSHERPA_ONNX_ENABLE_BINARY=OFF \
        -DSHERPA_ONNX_ENABLE_PORTAUDIO=OFF -DSHERPA_ONNX_ENABLE_WEBSOCKET=OFF >&2
    cmake --build "$build_root/build" --parallel 6 >&2
    cmake --install "$build_root/build" --prefix "$install_root" >&2
    touch "$install_root/.complete"
fi
printf '%s\n' "$install_root/lib"
