#!/usr/bin/env bash
# Static checks and tests for LazyPharm. Run from anywhere.
set -euo pipefail

addon="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$addon/.."
LUAC="$(command -v luac5.1 || command -v luac)"
LUA="$(command -v lua5.1 || command -v lua)"

echo "== syntax"
for f in "$addon"/*.lua "$addon"/tests/*.lua "$addon"/tools/tests/*.lua; do
	"$LUAC" -p "$f"
done

echo "== TOC files"
listed=()
while IFS= read -r line; do
	line="${line%$'\r'}"
	[[ -z "$line" || "$line" == \#\#* ]] && continue
	[[ -f "$addon/$line" ]] || { echo "missing TOC file: $line"; exit 1; }
	listed+=("$line")
done < "$addon/LazyPharm.toc"
for f in "$addon"/*.lua; do
	name="$(basename "$f")"
	printf '%s\n' "${listed[@]}" | grep -qx "$name" || { echo "not in TOC: $name"; exit 1; }
done
grep -q '^## Interface: 16001$' "$addon/LazyPharm.toc"
grep -q '^## SavedVariables: LazyPharmDB$' "$addon/LazyPharm.toc"

echo "== unit tests"
"$LUA" "$addon/tests/run.lua"
echo "== smoke test"
"$LUA" "$addon/tests/smoke.lua"
for combat_mode in restricted unknown broken callback; do
	"$LUA" "$addon/tests/smoke.lua" "$combat_mode"
done
echo "== SQLite importer tests"
export PYTHONDONTWRITEBYTECODE=1
python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$addon/tools/lazypharm_sync.py"
timeout 60 python3 -m unittest discover -s "$addon/tools/tests" -t "$addon/tools/tests"
echo "all checks passed"
