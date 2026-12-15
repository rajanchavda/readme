#!/bin/bash
# Usage: scripts/vendor_pdfjs.sh
# Vendors the legacy build of PDF.js into Readme/Web/foliate/vendor/pdfjs/, for foliate's pdf.js.
#
# The legacy build, because the modern one calls Map.prototype.getOrInsertComputed,
# Promise.withResolvers and Uint8Array.fromBase64 with no fallback, and macOS 14's WebKit can lack
# them. The legacy build carries core-js polyfills for them.
#
# Takes pdf.mjs, pdf.worker.mjs, cmaps/, standard_fonts/, wasm/ and the licence from the npm
# tarball (checked against a pinned SHA-256), and the two layer stylesheets foliate reads from the
# PDF.js repository at the same tag. Ships no .map files. Writes what it took to VERSION.
set -euo pipefail
cd "$(dirname "$0")/.."

version=5.5.207
sha256=c2c712782804f9b8783c20ec9a6c2497ca417d3b42121901a9bf1087b18ea6fa
tarball="https://registry.npmjs.org/pdfjs-dist/-/pdfjs-dist-$version.tgz"
css="https://raw.githubusercontent.com/mozilla/pdf.js/refs/tags/v$version/web"
dest=Readme/Web/foliate/vendor/pdfjs
work=scratchpad/vendor-pdfjs

rm -rf "$work" && mkdir -p "$work/x"
curl -sfL -o "$work/pdfjs.tgz" "$tarball"
actual=$(shasum -a 256 "$work/pdfjs.tgz" | cut -d' ' -f1)
if [ "$actual" != "$sha256" ]; then
  echo "error: pdfjs-dist-$version.tgz has SHA-256 $actual, expected $sha256" >&2
  exit 1
fi
tar -xzf "$work/pdfjs.tgz" -C "$work/x"
package="$work/x/package"

rm -rf "$dest" && mkdir -p "$dest"
cp "$package/legacy/build/pdf.mjs" "$package/legacy/build/pdf.worker.mjs" "$dest/"
cp "$package/LICENSE" "$dest/LICENSE"
cp -R "$package/cmaps" "$package/standard_fonts" "$package/wasm" "$dest/"
for name in text_layer_builder.css annotation_layer_builder.css; do
  curl -sfL -o "$dest/$name" "$css/$name"
done
find "$dest" -name '*.map' -delete

{
  echo "pdfjs-dist $version, legacy build"
  echo "tarball $tarball"
  echo "sha256 $sha256"
  echo "stylesheets $css/{text_layer_builder,annotation_layer_builder}.css"
  echo
  echo "sizes (bytes):"
  (cd "$dest" && find . -type f ! -name VERSION | sort | while read -r file; do
    echo "  $(wc -c < "$file" | tr -d ' ') ${file#./}"
  done)
  echo "  total $(find "$dest" -type f ! -name VERSION -exec cat {} + | wc -c | tr -d ' ')"
} > "$dest/VERSION"

rm -rf "$work"
echo "Vendored PDF.js $version into $dest"
