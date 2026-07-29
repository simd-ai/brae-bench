#!/usr/bin/env bash
# Build, verify and publish every sample. This is the definition of the published set -- adding a sample means
# adding a line here, so the branches on the remote and this file cannot drift apart.
#
#   ./publish_all.sh              build, verify, push all
#   DRY_RUN=1 ./publish_all.sh    build and verify only
#   ./publish_all.sh kepsilon-pitzDaily cyclic-taylorCouette      just these
#
# Every sample is rebuilt and re-run here rather than pushed from a stale build directory, so what lands on the
# remote is what was verified in this invocation. Expect a few minutes: pitzDaily-1M alone takes ~90 s to solve.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
V="${BRAE_VALIDATION:-$HERE/../brae/validation}"

# name                          mode  args...
SAMPLES=(
    # timing: one case at several sizes, fixed timestep, for comparing machines.
    # deltaT is per mesh and was found by running it -- see the header of add_sample.sh.
    "pitzDaily-12k               new   1 1000 1e-4"
    "pitzDaily-110k              new   3 1000 5e-6"
    "pitzDaily-1M                new   9 2500 1.5e-6"
    "pitzDaily-12k-backward      new   1 1000 1e-4 DDT=backward"

    # capability: one per thing brae does, taken from the validation suite.
    "kepsilon-pitzDaily          from  $V/pitzDaily          1000 200"
    "komegasst-airfoil           from  $V/airfoil4_run       1000 200"
    "realizableke-channel        from  $V/rkechan_cf         1000 200"
    "komegasstlm-flatPlate       from  $V/lmFlatPlate        1000 200"
    "spalartallmaras-airfoil     from  $V/saf_drift          1000 200"
    "laminar-mrf-rotCylinders    from  $V/rotatingCylinders  1000 200"
    "mrf-turbulent-rotCyl        from  $V/rotCylTurb         1000 200"
    "cyclic-taylorCouette        from  $V/tc_wedge           1000 200"
    "cyclicami-taylorCouette     from  $V/tc_wedge_ami       1000 200"
    "fvoptions-rotorDisk         from  $V/rotorDisk          1000 200"
    "fvoptions-forces-car        from  $V/simpleCar          1000 200"
    "forces-motorBike            from  $V/motorBike          2000 100"
)

# Deliberately absent, so nobody re-adds them without reading why:
#   pipeCyclic       contains codedFixedValue; brae refuses coded BCs in a sample (add_sample.sh explains)
#   turbineSiting    its fvOptions use selectionMode cellSet; brae selects by cellZone and refuses the case
#   cyclicChannel*   ctest fixtures with no 0/ fields -- meshes, not runnable cases
#   CrankNicolson    diverges from an impulsive start (1e-4 and 2e-5, with and without off-centring); it needs
#                    a developed initial field before it can be a sample

want=("$@")
pass=(); fail=()
for spec in "${SAMPLES[@]}"; do
    read -r name mode rest <<< "$spec"
    if [ ${#want[@]} -gt 0 ]; then
        printf '%s\n' "${want[@]}" | grep -qx "$name" || continue
    fi
    env_prefix=""
    case "$rest" in *DDT=*) env_prefix="${rest##* }"; rest="${rest% *}";; esac
    # shellcheck disable=SC2086
    if env $env_prefix "$HERE/add_sample.sh" "$mode" "$name" $rest; then
        pass+=("$name")
    else
        fail+=("$name")
    fi
done

echo
echo "$([ -n "${DRY_RUN:-}" ] && echo "verified" || echo "published") ${#pass[@]}: ${pass[*]}"
[ ${#fail[@]} -eq 0 ] || { echo "FAILED ${#fail[@]}: ${fail[*]}"; exit 1; }
