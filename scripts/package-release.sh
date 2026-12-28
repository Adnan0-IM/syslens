#!/usr/bin/env bash
# Package a compiled SysLens binary for a GitHub release.
set -euo pipefail

if [[ $# -lt 2 || $# -gt 3 ]]; then
    echo "usage: $0 <syslens-binary> <output-dir> [version]" >&2
    exit 2
fi

binary="$1"
outdir="$2"
if [[ ! -x "$binary" ]]; then
    echo "package-release: binary not found or not executable: $binary" >&2
    exit 1
fi
binary="$(cd "$(dirname "$binary")" && pwd)/$(basename "$binary")"

reported="$("$binary" --version)"
version="${3:-${reported#syslens }}"
if [[ "$reported" != "syslens $version" ]]; then
    echo "package-release: binary reports '$reported', expected 'syslens $version'" >&2
    exit 1
fi
if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "package-release: version must be X.Y.Z, got: $version" >&2
    exit 1
fi

arch="$(uname -m)"
case "$arch" in
    x86_64|aarch64) ;;
    *)
        echo "package-release: unsupported architecture: $arch" >&2
        exit 1
        ;;
esac

name="syslens-v${version}-linux-${arch}"
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
mkdir -p "$outdir"
outdir="$(cd "$outdir" && pwd)"

tmp="$(mktemp -d "${TMPDIR:-/tmp}/syslens-package.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

stage="$tmp/$name"
mkdir -p "$stage"
cp "$binary" "$stage/syslens"
chmod 0755 "$stage/syslens"
cp "$repo_root/README.md" "$stage/README.md"
if [[ -f "$repo_root/LICENSE" ]]; then
    cp "$repo_root/LICENSE" "$stage/LICENSE"
fi

archive="$outdir/$name.tar.gz"
tar -czf "$archive" -C "$tmp" "$name"
(
    cd "$outdir"
    sha256sum "$(basename "$archive")" > "$(basename "$archive").sha256"
)

echo "packaged: $archive"
echo "checksum: $archive.sha256"
