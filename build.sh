#!/usr/bin/env bash
# Packages LazyPharm/dist/LazyPharm.zip with a single top-level
# LazyPharm/ folder holding only the TOC-listed runtime files and the README,
# then verifies the archive against the source bytes.
# Development files (tests/, tools/) are never in the addon package; the
# SQLite companion is packaged separately as dist/LazyPharm-sync.zip.
set -euo pipefail

addon="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$addon/dist/LazyPharm.zip"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT

files=(LazyPharm.toc README.md)
while IFS= read -r line; do
	line="${line%$'\r'}"
	[[ -z "$line" || "$line" == \#\#* ]] && continue
	files+=("$line")
done < "$addon/LazyPharm.toc"

mkdir -p "$stage/LazyPharm" "$addon/dist"
for f in "${files[@]}"; do
	cp "$addon/$f" "$stage/LazyPharm/$f"
done
rm -f "$out"
(cd "$stage" && zip -q -X -r "$out" LazyPharm)

# Verify integrity, layout and contents.
unzip -tq "$out" >/dev/null
mapfile -t entries < <(unzip -Z1 "$out")
expected=$((${#files[@]} + 1)) # files plus the directory entry
[[ ${#entries[@]} -eq $expected ]] || { echo "unexpected entry count: ${#entries[@]} (want $expected)"; exit 1; }
for e in "${entries[@]}"; do
	[[ "$e" == LazyPharm/* ]] || { echo "entry outside LazyPharm/: $e"; exit 1; }
done
for f in "${files[@]}"; do
	unzip -p "$out" "LazyPharm/$f" | cmp -s - "$addon/$f" || { echo "content mismatch: $f"; exit 1; }
done
echo "built $out (${#files[@]} files, verified)"

# The SQLite importer/watcher is a separate companion, never loaded in game.
sync="$addon/dist/LazyPharm-sync.zip"
sync_files=(lazypharm_sync.py README.md)
rm -rf "$stage/LazyPharm-sync" && mkdir -p "$stage/LazyPharm-sync"
for f in "${sync_files[@]}"; do
	cp "$addon/tools/$f" "$stage/LazyPharm-sync/$f"
done
rm -f "$sync"
(cd "$stage" && zip -q -X -r "$sync" LazyPharm-sync)
unzip -tq "$sync" >/dev/null
[[ $(unzip -Z1 "$sync" | wc -l) -eq $((${#sync_files[@]} + 1)) ]] || { echo "unexpected sync entries"; exit 1; }
for f in "${sync_files[@]}"; do
	unzip -p "$sync" "LazyPharm-sync/$f" | cmp -s - "$addon/tools/$f" || { echo "content mismatch: tools/$f"; exit 1; }
done
echo "built $sync (${#sync_files[@]} files, verified)"
