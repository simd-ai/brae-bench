# brae-bench

Benchmark samples for [brae](https://github.com/simd-ai/brae). **One sample per branch** — this `main` branch
holds only the tooling and this README. `brae benchmark <sample>` pulls the matching branch and runs it.

```bash
brae benchmark                  # the default sample, pitzDaily-1M
brae benchmark --list           # every sample published here
brae benchmark pitzDaily-110k   # a named one
```

Samples are pulled shallowly and cached under `~/.cache/brae/bench/`, so the second run of a sample costs
nothing. `BRAE_BENCH_REFRESH=1 brae benchmark <sample>` re-pulls.

## Published samples

| branch | cells | `deltaT` | on disk | measured on a GB10 | for |
|---|---|---|---|---|---|
| `pitzDaily-12k` | 12 225 | 1e-4 | 0.7 MB | 4.0 s, 156 MB | smoke test — proves a node works, too small to time meaningfully |
| `pitzDaily-110k` | 110 025 | 5e-6 | 5.9 MB | 6.5 s, 275 MB | small cards |
| `pitzDaily-1M` | 990 225 | 1.5e-6 | 58 MB | 77 s, 1363 MB | **the default** — the smallest mesh that measures the solver rather than start-up |

All three are the OpenFOAM `pimpleFoam/RAS/pitzDaily` tutorial with the blockMesh cell counts multiplied, run for
100 fixed timesteps with kEpsilon URANS. Memory is peak process RSS on unified memory, which over-states what a
discrete card needs — `min_vram_mb` is set above it deliberately.

**`deltaT` is per mesh and is not derived from the scale.** Refining the mesh raises the Courant number, and the
tutorial's `1e-4` diverges to NaN within a few steps on anything finer than the stock 12 k mesh — scaling it as
`1/M` is not enough either (`3.3e-5` still blew up at 110 k). Each value above was found by running the sample.
`make_sample.sh` runs every sample it builds and deletes any that diverges, because a benchmark that NaNs still
produces a runtime, which is worse than producing nothing.

## What a sample branch contains

A standard OpenFOAM case (`0/ constant/ system/`, mesh gzipped — brae reads `.gz` natively) plus a manifest:

```json
{
  "sample": "pitzDaily-1M",
  "description": "pitzDaily backward-facing step, kEpsilon URANS, 100 fixed steps at dt=1e-4",
  "cells": 990225,
  "min_vram_mb": 2000,
  "solver": "pimpleFoam"
}
```

The manifest is what makes a result self-describing: cell count and solver come from it, not from parsing solver
output. A branch without one is not a benchmark, and brae refuses it.

`min_vram_mb` is what the scheduler filters nodes on, so it must come from a **measured** run — too low and a
card is handed a job that OOMs, too high and healthy nodes are excluded.

## Rules for a sample

- **No coded boundary conditions.** `codedFixedValue`, `codedMixed`, `#codeStream` and `codedFunctionObject`
  carry source that brae compiles with NVRTC and runs on the GPU. brae **refuses** any sample containing them,
  because a benchmark that can ship code is a way to run code on every contributor's machine. Benchmarks measure
  the solver; they have no reason to contain code.
- **Fixed timestep.** `adjustTimeStep no` and a fixed `deltaT`, so every machine marches the same number of
  steps and the numbers compare. brae refuses `adjustTimeStep yes` anyway.
- **No results.** `0/` only — no time directories, no `postProcessing`, no logs.
- **Branches are orphans**, sharing no history, so pulling one sample does not drag the others.

Results carry the branch's `sample_commit`. Regenerating a sample therefore invalidates comparison with numbers
taken before the change — regenerate deliberately, and prefer adding a new sample over editing an old one.

> Anyone who can push here changes what every node in the Brae network runs. Treat write access to this
> repository as production access.

## Adding a sample

```bash
./make_sample.sh <name> <mesh-scale> <min-vram-mb> <deltaT>
./make_sample.sh pitzDaily-5M 20 6000 5e-7     # scale multiplies the blockMesh nx,ny
./publish.sh pitzDaily-5M                      # orphan branch + push
```

`make_sample.sh` needs OpenFOAM v2412 for `blockMesh` (set `OFBASHRC` if it is not at
`/usr/lib/openfoam/openfoam2412/etc/bashrc`) and a built `brae` (set `BRAE`). It generates the mesh, runs the
sample, and then:

- **deletes the sample if it diverges** — pick a smaller `deltaT` and try again;
- **refuses to finish if `min_vram_mb` is below the memory it just measured**, so the manifest cannot claim a
  sample is smaller than it is.

Expect to find `deltaT` by bisection: start an order of magnitude below the next-coarser sample's value.

### Samples too large for git

Roughly 1 MB per 20 k cells after gzip, so a 5 M-cell sample is ~300 MB in one branch. Past ~1 M cells, use Git
LFS for `constant/polyMesh/*` rather than committing them directly. Do not add a manifest field pointing at a
tarball URL somewhere else: the whole point of the pinned-repository rule in brae is that the case comes from
here and nowhere else.
