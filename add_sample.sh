#!/usr/bin/env bash
# Add a benchmark sample: generate it, prove it runs, publish it as its own branch.
#
#   ./add_sample.sh <name> <mesh-scale> <min-vram-mb> <deltaT>
#   ./add_sample.sh pitzDaily-110k 3 1000 5e-6
#   DRY_RUN=1 ./add_sample.sh pitzDaily-5M 20 6000 5e-7      # build and verify, do not push
#
# The case is the OpenFOAM pimpleFoam/RAS/pitzDaily tutorial with the blockMesh (nx ny) counts multiplied by
# <mesh-scale>: 1 = the stock 12k cells, 3 ~ 110k, 9 ~ 990k, 20 ~ 4.9M.
#
# Nothing is written into this repository. The build goes to $BRAE_BENCH_BUILD (default /tmp/brae-bench-build)
# and the push happens from a scratch clone, because a sample's branch is the only copy that should exist -- a
# second one in the working tree is the same 65 MB committed twice, and the two drift.
#
# Three rules are enforced here rather than trusted:
#
#   deltaT IS PER MESH AND MUST BE MEASURED. Refining the mesh raises the Courant number, and the tutorial's
#   1e-4 goes to NaN within a few steps on anything finer than the stock 12k mesh -- scaling it as 1/M is not
#   enough either (3.3e-5 still blew up at 110k; 5e-6 is stable). So the sample is RUN, and a diverged one is
#   deleted instead of published. A benchmark that NaNs is worse than none: it still produces a runtime.
#
#   min_vram_mb IS WHAT THE SCHEDULER FILTERS NODES ON, so it is checked against the memory actually measured.
#   Too low and a card is handed a job that OOMs; too high and healthy nodes are excluded.
#
#   NO CODED BOUNDARY CONDITIONS. codedFixedValue, codedMixed, #codeStream and codedFunctionObject carry source
#   that brae compiles with NVRTC and runs on the GPU, so a sample containing them is a way to run code on every
#   contributor's machine. brae refuses such a case; this refuses to publish one.
#
# Publishing the same name again replaces that branch, and results carry `sample_commit` -- so it invalidates
# comparison with numbers taken before. Prefer adding a new sample over changing an old one.
set -euo pipefail

NAME="${1:?sample name, e.g. pitzDaily-110k}"
SCALE="${2:?blockMesh cell-count multiplier, e.g. 3}"
MINVRAM="${3:?min VRAM in MB}"
DT="${4:?fixed deltaT for this mesh, e.g. 5e-6}"

STEPS="${STEPS:-100}"
BUILD="${BRAE_BENCH_BUILD:-/tmp/brae-bench-build}"
REMOTE="${BRAE_BENCH_REMOTE:-git@github.com:simd-ai/brae-bench.git}"
OFBASHRC="${OFBASHRC:-/usr/lib/openfoam/openfoam2412/etc/bashrc}"
BRAE="${BRAE:-$(command -v brae || echo /home/ghost/cudafoam/brae/build/brae)}"
DRY_RUN="${DRY_RUN:-}"

OUT="$BUILD/$NAME"

# ---- 1. generate -------------------------------------------------------------------------------------------
[ -f "$OFBASHRC" ] || { echo "OpenFOAM not found at $OFBASHRC (set OFBASHRC)"; exit 1; }
# OpenFOAM's config is not written for `set -eu` and complains when sourced non-interactively; check the result
# rather than the exit status.
set +eu
# shellcheck disable=SC1090
source "$OFBASHRC" 2>/dev/null
set -eu
command -v blockMesh > /dev/null || { echo "blockMesh not on PATH after sourcing $OFBASHRC"; exit 1; }

BASE="$FOAM_TUTORIALS/incompressible/pimpleFoam/RAS/pitzDaily"
[ -d "$BASE" ] || { echo "tutorial not found: $BASE"; exit 1; }

echo "==> $NAME  (scale x$SCALE, $STEPS steps at dt=$DT)"
rm -rf "$OUT"; mkdir -p "$OUT"
cp -r "$BASE"/0 "$BASE"/constant "$BASE"/system "$OUT"/

# Multiply the (nx ny nz) triples in blockMeshDict. nz stays 1 -- pitzDaily is 2D.
python3 - "$OUT/system/blockMeshDict" "$SCALE" <<'PY'
import re, sys
path, m = sys.argv[1], int(sys.argv[2])
out = []
for line in open(path):
    hit = re.fullmatch(r'\((\d+)\s+(\d+)\s+(\d+)\)', line.strip())
    out.append(re.sub(r'\(\d+\s+\d+\s+\d+\)',
                      f'({int(hit[1]) * m} {int(hit[2]) * m} {int(hit[3])})', line) if hit else line)
open(path, 'w').writelines(out)
PY

# Fixed timestep, one write at the end: every machine marches the same steps, with no I/O skew in the timing.
END=$(python3 -c "print(f'{$DT * $STEPS:.10g}')")
for kv in "startFrom startTime" "startTime 0" "adjustTimeStep no" "deltaT $DT" "endTime $END" \
          "writeControl timeStep" "writeInterval $STEPS" "purgeWrite 0"; do
    foamDictionary -entry "${kv% *}" -set "${kv#* }" "$OUT/system/controlDict" > /dev/null 2>&1
done

( cd "$OUT" && blockMesh > log.blockMesh 2>&1 ) || { echo "blockMesh failed:"; tail -20 "$OUT/log.blockMesh"; exit 1; }
CELLS=$(grep -o 'nCells:[0-9]*' "$OUT/constant/polyMesh/owner" | head -1 | cut -d: -f2)

# A sample ships the case and nothing else.
rm -rf "$OUT"/log.* "$OUT"/postProcessing "$OUT"/0/*.orig
gzip -9 "$OUT"/constant/polyMesh/*                      # brae reads .gz natively; ~14x on mesh files

cat > "$OUT/brae-bench.json" <<EOF
{
  "sample": "$NAME",
  "description": "pitzDaily backward-facing step, kEpsilon URANS, $STEPS fixed steps at dt=$DT",
  "cells": $CELLS,
  "min_vram_mb": $MINVRAM,
  "solver": "pimpleFoam"
}
EOF

# ---- 2. verify ---------------------------------------------------------------------------------------------
if grep -rlE "codedFixedValue|codedMixed|#codeStream|codedFunctionObject" "$OUT" 2>/dev/null | head -1 | grep -q .; then
    echo "    !! contains coded boundary conditions, which brae will not run"; rm -rf "$OUT"; exit 1
fi
[ -x "$BRAE" ] || { echo "    !! brae not found at $BRAE (set BRAE) -- cannot verify"; exit 1; }

echo "    verifying with $BRAE ..."
probe="$(mktemp -d)"; trap 'rm -rf "$probe"' EXIT
cp -r "$OUT" "$probe/case"
if ! /usr/bin/time -v "$BRAE" -case "$probe/case" > "$probe/run.log" 2> "$probe/time.log"; then
    echo "    !! FAILED to run:"; tail -5 "$probe/run.log"; rm -rf "$OUT"; exit 1
fi
if grep -qiE '\bnan\b|\binf\b' "$probe/run.log"; then
    echo "    !! DIVERGED at dt=$DT -- use a smaller deltaT:"; tail -3 "$probe/run.log"; rm -rf "$OUT"; exit 1
fi
RSS_MB=$(( $(grep -oP 'Maximum resident set size \(kbytes\): \K[0-9]+' "$probe/time.log") / 1024 ))
SECS=$(grep -oP 'Elapsed \(wall clock\).*?: \K.*' "$probe/time.log")
echo "    $CELLS cells, $(du -sh "$OUT" | cut -f1), ran in $SECS, peak RSS ${RSS_MB} MB"
if [ "$MINVRAM" -lt "$RSS_MB" ]; then
    echo "    !! min_vram_mb=$MINVRAM is below the ${RSS_MB} MB measured -- raise it"; exit 1
fi

# ---- 3. publish as an orphan branch --------------------------------------------------------------------------
# From a scratch clone, never this working tree: an orphan checkout deletes everything not in the new branch.
if [ -n "$DRY_RUN" ]; then
    echo "    DRY_RUN: built and verified at $OUT, not pushed"
    trap - EXIT; rm -rf "$probe"; exit 0
fi

work="$(mktemp -d)"
git clone --quiet "$REMOTE" "$work" 2>/dev/null || git init --quiet "$work"
(
    cd "$work"
    git checkout --quiet --orphan "$NAME" 2>/dev/null || git checkout --quiet -B "$NAME"
    git rm -rqf --cached . 2>/dev/null || true
    find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    cp -r "$OUT"/. .
    git add -A
    git commit --quiet -m "$NAME: $CELLS cells, $STEPS steps at dt=$DT"
    git push --quiet --force -u origin "$NAME"
)
rm -rf "$work"
echo "    published: $NAME  ->  $REMOTE"
echo
echo "verify:  cd /tmp && brae benchmark $NAME"
