#!/usr/bin/env bash
# Build one benchmark sample under samples/<name>/ from the OpenFOAM pimpleFoam/RAS/pitzDaily tutorial.
#
#   ./make_sample.sh <name> <mesh-scale> <min-vram-mb> <deltaT>
#   ./make_sample.sh pitzDaily-110k 3 2000 5e-6
#
# The scale multiplies the blockMesh (nx ny) counts, so 1 = the tutorial's 12k cells, 3 ~ 110k, 9 ~ 990k,
# 20 ~ 4.9M. Every sample is fixed-timestep: brae refuses `adjustTimeStep yes`, and a variable dt would make two
# machines march different numbers of steps, which is not a benchmark.
#
# deltaT IS PER MESH AND MUST BE MEASURED, NOT DERIVED. Refining the mesh raises the Courant number, and the
# tutorial's 1e-4 diverges to NaN within a few steps on anything finer than the stock 12k mesh -- scaling it as
# 1/M is not enough either (3.3e-5 still blew up at 110k; 5e-6 is stable). So the script RUNS the sample it just
# built and refuses to leave a diverged one behind. A benchmark that NaNs is worse than no benchmark: it still
# produces a runtime.
#
# Regenerating a sample changes the mesh byte-for-byte only if the scale changed, but it DOES change the commit,
# and results carry `sample_commit` -- so a regenerated sample invalidates comparison against older numbers.
# Regenerate deliberately.
set -euo pipefail

NAME="${1:?sample name, e.g. pitzDaily-110k}"
SCALE="${2:?blockMesh cell-count multiplier, e.g. 3}"
MINVRAM="${3:?min VRAM in MB, measured not guessed}"
DT="${4:?fixed deltaT for this mesh, e.g. 5e-6 -- must be verified stable, see the header}"
STEPS="${STEPS:-100}"
BRAE="${BRAE:-$(command -v brae || echo /home/ghost/cudafoam/brae/build/brae)}"

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/samples/$NAME"
OFBASHRC="${OFBASHRC:-/usr/lib/openfoam/openfoam2412/etc/bashrc}"

[ -f "$OFBASHRC" ] || { echo "OpenFOAM not found at $OFBASHRC (set OFBASHRC)"; exit 1; }
# OpenFOAM's own config emits a harmless `pop_var_context` complaint when sourced non-interactively, and it is
# not written for `set -eu` -- so relax both across the source and check the result instead of the exit status.
# shellcheck disable=SC1090
set +eu
source "$OFBASHRC" 2>/dev/null
set -eu
command -v blockMesh > /dev/null || { echo "blockMesh not on PATH after sourcing $OFBASHRC"; exit 1; }
BASE="$FOAM_TUTORIALS/incompressible/pimpleFoam/RAS/pitzDaily"
[ -d "$BASE" ] || { echo "tutorial not found: $BASE"; exit 1; }

echo "==> $NAME  (scale x$SCALE, $STEPS steps at dt=$DT)"
rm -rf "$OUT"; mkdir -p "$OUT"
cp -r "$BASE"/0 "$BASE"/constant "$BASE"/system "$OUT"/

# Scale the mesh: multiply the (nx ny nz) triples in blockMeshDict. nz stays 1 -- pitzDaily is 2D.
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

# Fixed timestep, one write at the end: every backend marches exactly $STEPS steps with no I/O skew.
END=$(python3 -c "print(f'{$DT * $STEPS:.10g}')")
for kv in "startFrom startTime" "startTime 0" "adjustTimeStep no" "deltaT $DT" "endTime $END" \
          "writeControl timeStep" "writeInterval $STEPS" "purgeWrite 0"; do
    foamDictionary -entry "${kv% *}" -set "${kv#* }" "$OUT/system/controlDict" > /dev/null 2>&1
done

( cd "$OUT" && blockMesh > log.blockMesh 2>&1 ) || { echo "blockMesh failed:"; tail -20 "$OUT/log.blockMesh"; exit 1; }

CELLS=$(grep -o 'nCells:[0-9]*' "$OUT/constant/polyMesh/owner" | head -1 | cut -d: -f2)

# A template ships the case and nothing else: no logs, no results, no mesh-generation leftovers.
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

# ---- verify: the sample must actually run ------------------------------------------------------------------
# On a COPY, so the template keeps shipping 0/ and nothing else. A diverged sample is deleted rather than left
# on disk to be published by mistake.
if [ ! -x "$BRAE" ]; then
    echo "    !! brae not found at $BRAE -- sample NOT verified. Set BRAE and re-run before publishing."
    exit 1
fi
echo "    verifying with $BRAE ..."
probe="$(mktemp -d)"; trap 'rm -rf "$probe"' EXIT
cp -r "$OUT" "$probe/case"
if ! /usr/bin/time -v "$BRAE" -case "$probe/case" > "$probe/run.log" 2> "$probe/time.log"; then
    echo "    !! FAILED: the sample does not run. Last lines:"; tail -5 "$probe/run.log"
    rm -rf "$OUT"; exit 1
fi
if grep -qiE '\bnan\b|\binf\b' "$probe/run.log"; then
    echo "    !! DIVERGED at dt=$DT: pick a smaller deltaT for this mesh. Last lines:"; tail -3 "$probe/run.log"
    rm -rf "$OUT"; exit 1
fi
RSS_MB=$(( $(grep -oP 'Maximum resident set size \(kbytes\): \K[0-9]+' "$probe/time.log") / 1024 ))
SECS=$(grep -oP 'Elapsed \(wall clock\).*?: \K.*' "$probe/time.log")

echo "    $CELLS cells, $(du -sh "$OUT" | cut -f1) on disk, ran in $SECS, peak RSS ${RSS_MB} MB -> $OUT"
if [ "$MINVRAM" -lt "$RSS_MB" ]; then
    echo "    !! min_vram_mb=$MINVRAM is below the ${RSS_MB} MB just measured -- raise it before publishing."
    exit 1
fi
