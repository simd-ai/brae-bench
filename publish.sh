#!/usr/bin/env bash
# Publish samples/<name>/ as the orphan branch <name>.
#
#   ./publish.sh pitzDaily-1M            one sample
#   ./publish.sh --all                   every sample under samples/
#   DRY_RUN=1 ./publish.sh --all         print what it would do, touch nothing
#
# Each sample becomes an ORPHAN branch: no shared history, so `git clone --depth 1 --branch <name>` fetches that
# sample alone and not the others. main keeps only the tooling and the README.
#
# Publishing is done from a scratch clone in /tmp, never from this working tree -- an orphan checkout would
# otherwise delete your samples/ directory, and a mistake here is a force-push away from being permanent.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
REMOTE="${BRAE_BENCH_REMOTE:-git@github.com:simd-ai/brae-bench.git}"
DRY_RUN="${DRY_RUN:-}"

# This directory sits inside another git repository (cudafoam). If brae-bench has not been made a repository of
# its own, every git command run here silently applies to the PARENT -- which is how 65 MB of sample meshes once
# got committed to the wrong remote. Publishing itself is safe (it works from a scratch clone), but if the
# nesting is unfixed then so is everything else you are about to type, so stop and say so.
top="$(git -C "$HERE" rev-parse --show-toplevel 2>/dev/null || true)"
if [ "$top" != "$HERE" ]; then
    echo "STOP: $HERE is not its own git repository."
    [ -n "$top" ] && echo "      git commands here currently apply to: $top"
    echo "      Fix with:  cd $HERE && git init && git branch -M main"
    echo "      Then check: git rev-parse --show-toplevel   ->  must print $HERE"
    exit 1
fi

run() { if [ -n "$DRY_RUN" ]; then echo "    would: $*"; else "$@"; fi; }

samples=()
if [ "${1:-}" = "--all" ]; then
    for d in "$HERE"/samples/*/; do samples+=("$(basename "$d")"); done
else
    [ $# -ge 1 ] || { echo "usage: $0 <sample>... | --all"; exit 1; }
    samples=("$@")
fi

for name in "${samples[@]}"; do
    src="$HERE/samples/$name"
    [ -d "$src" ]                  || { echo "no such sample: samples/$name"; exit 1; }
    [ -f "$src/brae-bench.json" ]  || { echo "samples/$name has no brae-bench.json manifest"; exit 1; }
    [ -d "$src/constant/polyMesh" ] || { echo "samples/$name has no mesh"; exit 1; }

    # The rule brae enforces on the other end. Catching it here means never publishing a branch that every node
    # would refuse anyway -- and never publishing one that an older brae might not.
    if grep -rlE "codedFixedValue|codedMixed|#codeStream|codedFunctionObject" "$src" 2>/dev/null | head -1 | grep -q .; then
        echo "REFUSING $name: it contains coded boundary conditions, which brae will not run"; exit 1
    fi

    echo "==> $name  ($(du -sh "$src" | cut -f1))"
    work="$(mktemp -d)"
    run git clone --quiet "$REMOTE" "$work" 2>/dev/null || run git init --quiet "$work"
    if [ -z "$DRY_RUN" ]; then
        cd "$work"
        git checkout --quiet --orphan "$name" 2>/dev/null || git checkout --quiet -B "$name"
        git rm -rqf --cached . 2>/dev/null || true
        find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
        cp -r "$src"/. .
        git add -A
        git commit --quiet -m "$name: $(python3 -c "import json;m=json.load(open('brae-bench.json'));print(f\"{m['cells']} cells, {m['description']}\")")"
        git push --quiet -u origin "$name"
        cd - > /dev/null
    else
        echo "    would: publish $src as orphan branch $name"
    fi
    rm -rf "$work"
    [ -n "$DRY_RUN" ] || echo "    published: $name"
done

echo
echo "verify against the real repository:"
echo "  cd /tmp && brae benchmark --list && brae benchmark"
