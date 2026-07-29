#!/usr/bin/env bash
# Add a sample: build it, prove it runs, publish it as its own branch.
#
#   ./add_sample.sh new  <name> <mesh-scale> <min-vram-mb> <deltaT>   scaled pitzDaily from the OF tutorial
#   ./add_sample.sh from <name> <case-dir> <min-vram-mb> [iters]      package a case brae already runs
#
#   ./add_sample.sh new  pitzDaily-110k 3 1000 5e-6
#   ./add_sample.sh from mrf-rotatingCylinders ../brae/validation/rotatingCylinders 1000
#   DRY_RUN=1 ./add_sample.sh ...                                     build and verify, do not push
#
# `new` makes TIMING samples: one case, several mesh sizes, fixed timestep, so numbers compare across machines.
# `from` makes CAPABILITY samples: one per thing brae can do (MRF, cyclic, AMI, fvOptions, each turbulence
# model), taken from the validation suite where they are already known to be correct. Both kinds carry a `kind`
# field in the manifest, because a 100-cell cyclic channel is proof of a feature, not a benchmark, and reporting
# it as a speed number would be nonsense.
#
# Nothing is written into this repository. The build goes to $BRAE_BENCH_BUILD (default /tmp/brae-bench-build)
# and the push happens from a scratch clone: a sample's branch is the only copy that should exist.
#
# Three rules are enforced rather than trusted:
#
#   THE SAMPLE IS RUN, and deleted if it diverges or fails. For `new`, deltaT is per mesh and must be measured --
#   the tutorial's 1e-4 goes to NaN on anything finer than the stock 12k mesh, and scaling it as 1/M is not
#   enough either (3.3e-5 still blew up at 110k; 5e-6 is stable). A benchmark that NaNs still produces a
#   runtime, which is worse than producing nothing.
#
#   min_vram_mb IS WHAT THE SCHEDULER FILTERS NODES ON, so it is checked against the memory actually measured.
#
#   NO CODED BOUNDARY CONDITIONS. codedFixedValue, codedMixed, #codeStream and codedFunctionObject carry source
#   that brae compiles with NVRTC and runs on the GPU, so a sample containing them is a way to run code on every
#   contributor's machine. brae refuses such a case; this refuses to publish one.
#
# Republishing a name replaces that branch, and results carry `sample_commit` -- so it invalidates comparison
# with numbers taken before. Prefer adding a sample over changing one.
set -euo pipefail

MODE="${1:?mode: new | from}"; shift

STEPS="${STEPS:-100}"
BUILD="${BRAE_BENCH_BUILD:-/tmp/brae-bench-build}"
REMOTE="${BRAE_BENCH_REMOTE:-git@github.com:simd-ai/brae-bench.git}"
OFBASHRC="${OFBASHRC:-/usr/lib/openfoam/openfoam2412/etc/bashrc}"
BRAE="${BRAE:-$(command -v brae || echo /home/ghost/cudafoam/brae/build/brae)}"
DRY_RUN="${DRY_RUN:-}"

source_openfoam()
{
    [ -f "$OFBASHRC" ] || { echo "OpenFOAM not found at $OFBASHRC (set OFBASHRC)"; exit 1; }
    # OpenFOAM's config is not written for `set -eu` and complains when sourced non-interactively; check the
    # result rather than the exit status.
    set +eu
    # shellcheck disable=SC1090
    source "$OFBASHRC" 2>/dev/null
    set -eu
}

case "$MODE" in
# ---- new: a scaled pitzDaily from the OpenFOAM tutorial ------------------------------------------------------
new)
    NAME="${1:?sample name}"; SCALE="${2:?mesh scale}"; MINVRAM="${3:?min vram mb}"; DT="${4:?deltaT}"
    OUT="$BUILD/$NAME"
    source_openfoam
    command -v blockMesh > /dev/null || { echo "blockMesh not on PATH"; exit 1; }
    BASE="$FOAM_TUTORIALS/incompressible/pimpleFoam/RAS/pitzDaily"
    [ -d "$BASE" ] || { echo "tutorial not found: $BASE"; exit 1; }

    echo "==> $NAME  (timing, scale x$SCALE, $STEPS steps at dt=$DT)"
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

    # Fixed timestep, one write at the end: every machine marches the same steps, no I/O skew in the timing.
    END=$(python3 -c "print(f'{$DT * $STEPS:.10g}')")
    for kv in "startFrom startTime" "startTime 0" "adjustTimeStep no" "deltaT $DT" "endTime $END" \
              "writeControl timeStep" "writeInterval $STEPS" "purgeWrite 0"; do
        foamDictionary -entry "${kv% *}" -set "${kv#* }" "$OUT/system/controlDict" > /dev/null 2>&1
    done
    # DDT / TURB cover the transient axes that are a dictionary change rather than a different case:
    #   DDT=backward ./add_sample.sh new pitzDaily-12k-backward 1 1000 1e-4
    #   TURB=kOmegaSST ./add_sample.sh new pitzDaily-12k-sst 1 1000 1e-4
    DDT="${DDT:-Euler}"
    TURB="${TURB:-}"
    foamDictionary -entry "ddtSchemes.default" -set "$DDT" "$OUT/system/fvSchemes" > /dev/null 2>&1
    [ -z "$TURB" ] || foamDictionary -entry "RAS.RASModel" -set "$TURB" \
        "$OUT/constant/turbulenceProperties" > /dev/null 2>&1

    ( cd "$OUT" && blockMesh > log.blockMesh 2>&1 ) \
        || { echo "blockMesh failed:"; tail -20 "$OUT/log.blockMesh"; exit 1; }
    KIND=timing
    DESC="pitzDaily backward-facing step, ${TURB:-kEpsilon} URANS, $DDT ddt, $STEPS fixed steps at dt=$DT"
    ;;

# ---- from: package a case brae already runs -----------------------------------------------------------------
from)
    NAME="${1:?sample name}"; SRC="${2:?case directory}"; MINVRAM="${3:?min vram mb}"; ITERS="${4:-200}"
    OUT="$BUILD/$NAME"
    [ -f "$SRC/constant/polyMesh/points" ] || [ -f "$SRC/constant/polyMesh/points.gz" ] \
        || { echo "$SRC has no mesh"; exit 1; }
    source_openfoam

    echo "==> $NAME  (capability, from $SRC)"
    rm -rf "$OUT"; mkdir -p "$OUT"
    # 0.orig wins where a case ships one: those cases keep mesh-level fields in 0/ and the flow fields in
    # 0.orig/ (OpenFOAM's restore0Dir convention), so 0/ alone would not start. Some validation directories are
    # ctest fixtures that build their fields in code and ship none at all -- those are not cases and cannot be
    # samples, so say so rather than failing later on a missing file.
    if   [ -f "$SRC/0.orig/U" ]; then cp -r "$SRC/0.orig" "$OUT/0"
    elif [ -f "$SRC/0/U" ];      then cp -r "$SRC/0"      "$OUT/0"
    else
        echo "    !! $SRC ships no start-time fields (no 0/U or 0.orig/U) -- it is a mesh fixture, not a case"
        rm -rf "$OUT"; exit 1
    fi
    cp -r "$SRC/constant" "$SRC/system" "$OUT"/

    # Bound the run. A capability sample answers "does brae still do this", not "is it converged", and an
    # unbounded case would sit in the network for minutes proving nothing extra.
    APP=$(grep -hoE "^ *application +[A-Za-z]+" "$OUT/system/controlDict" | awk '{print $2}' | head -1)
    foamDictionary -entry startFrom -set startTime "$OUT/system/controlDict" > /dev/null 2>&1 || true
    foamDictionary -entry startTime -set 0         "$OUT/system/controlDict" > /dev/null 2>&1 || true
    foamDictionary -entry endTime   -set "$ITERS"  "$OUT/system/controlDict" > /dev/null 2>&1 || true
    foamDictionary -entry writeInterval -set "$ITERS" "$OUT/system/controlDict" > /dev/null 2>&1 || true
    foamDictionary -entry purgeWrite -set 0        "$OUT/system/controlDict" > /dev/null 2>&1 || true
    KIND=capability
    TURB=$(grep -hoE "RASModel +[A-Za-z]+|simulationType +[A-Za-z]+" "$OUT/constant/turbulenceProperties" \
           2>/dev/null | awk '{print $2}' | paste -sd' ' -)
    DESC="$(basename "$SRC"), ${TURB:-laminar}, $ITERS iterations"
    ;;
*)
    echo "usage: $0 new|from ..."; exit 1;;
esac

# ---- common: trim, manifest, verify, publish -----------------------------------------------------------------
CELLS=$(grep -o 'nCells:[0-9]*' "$OUT/constant/polyMesh/owner" 2>/dev/null | head -1 | cut -d: -f2 || true)
[ -n "${CELLS:-}" ] || CELLS=$(zcat "$OUT/constant/polyMesh/owner.gz" 2>/dev/null \
                               | grep -o 'nCells:[0-9]*' | head -1 | cut -d: -f2 || echo 0)

# A sample ships the case and nothing else: no results, no logs, no post-processing.
rm -rf "$OUT"/log.* "$OUT"/postProcessing "$OUT"/0/*.orig "$OUT"/[1-9]* "$OUT"/0.[0-9]*
# Regular files only, at any depth: polyMesh can hold a sets/ subdirectory, and gzip refuses a directory.
find "$OUT/constant/polyMesh" -type f ! -name '*.gz' -exec gzip -9 {} +

if grep -rlE "codedFixedValue|codedMixed|#codeStream|codedFunctionObject" "$OUT" 2>/dev/null | head -1 | grep -q .; then
    echo "    !! contains coded boundary conditions, which brae will not run"; rm -rf "$OUT"; exit 1
fi
[ -x "$BRAE" ] || { echo "    !! brae not found at $BRAE (set BRAE)"; exit 1; }

echo "    verifying with $BRAE ..."
probe="$(mktemp -d)"; trap 'rm -rf "$probe"' EXIT
cp -r "$OUT" "$probe/case"
# -o keeps time's own report out of the solver's stderr, so a failure shows brae's message and not a memory table.
if ! /usr/bin/time -v -o "$probe/time.log" "$BRAE" -case "$probe/case" > "$probe/run.log" 2> "$probe/err.log"; then
    echo "    !! FAILED to run:"
    tail -4 "$probe/err.log" 2>/dev/null | sed 's/^/       /'
    tail -3 "$probe/run.log" | sed 's/^/       /'
    rm -rf "$OUT"; exit 1
fi
if grep -qiE '\bnan\b|\binf\b' "$probe/run.log"; then
    echo "    !! DIVERGED:"; tail -3 "$probe/run.log"; rm -rf "$OUT"; exit 1
fi
RSS_MB=$(( $(grep -oP 'Maximum resident set size \(kbytes\): \K[0-9]+' "$probe/time.log") / 1024 ))
SECS=$(grep -oP 'Elapsed \(wall clock\).*?: \K.*' "$probe/time.log")

# Cell count. blockMesh records it in the owner header, but a converted or edited mesh has no such note -- and
# a manifest saying "0 cells" is worse than useless, since the table and the scheduler both read it. The run we
# just did wrote a full field, and an OpenFOAM nonuniform list states its own length, so take it from there.
if [ "${CELLS:-0}" -eq 0 ]; then
    written=$(find "$probe/case" -maxdepth 1 -regex '.*/[0-9][0-9.e+-]*' | sort -V | tail -1)
    [ -z "$written" ] || CELLS=$(grep -A1 -m1 "^internalField" "$written/p" 2>/dev/null \
                                 | grep -oE '^[0-9]+$' | head -1)
    CELLS=${CELLS:-0}
fi

# Written after the run, so it can carry what the run measured.
cat > "$OUT/brae-bench.json" <<EOF
{
  "sample": "$NAME",
  "kind": "$KIND",
  "description": "$DESC",
  "cells": $CELLS,
  "min_vram_mb": $MINVRAM,
  "solver": "${APP:-pimpleFoam}"
}
EOF

echo "    $CELLS cells, $(du -sh "$OUT" | cut -f1), ran in $SECS, peak RSS ${RSS_MB} MB"
if [ "$MINVRAM" -lt "$RSS_MB" ]; then
    echo "    !! min_vram_mb=$MINVRAM is below the ${RSS_MB} MB measured -- raise it"; exit 1
fi

if [ -n "$DRY_RUN" ]; then
    echo "    DRY_RUN: built and verified at $OUT, not pushed"
    trap - EXIT; rm -rf "$probe"; exit 0
fi

# From a scratch clone, never this working tree: an orphan checkout deletes everything not in the new branch.
work="$(mktemp -d)"
git clone --quiet "$REMOTE" "$work" 2>/dev/null || git init --quiet "$work"
(
    cd "$work"
    git checkout --quiet --orphan "$NAME" 2>/dev/null || git checkout --quiet -B "$NAME"
    git rm -rqf --cached . 2>/dev/null || true
    find . -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
    cp -r "$OUT"/. .
    git add -A
    git commit --quiet -m "$NAME: $CELLS cells, $DESC"
    git push --quiet --force -u origin "$NAME"
)
rm -rf "$work"
echo "    published: $NAME"
