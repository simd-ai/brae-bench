# brae-bench

Samples for [brae](https://github.com/simd-ai/brae), one per branch — **timing** samples for comparing machines,
**capability** samples covering one thing brae can do each. Run one with `brae benchmark <sample>`, or
`brae benchmark` for the default; brae pulls the branch, caches it, and writes `brae-benchmark.json`.

### Timing

| sample | cells | solver | `deltaT` | |
|---|---|---|---|---|
| [`pitzDaily-12k`](../../tree/pitzDaily-12k) | 12 225 | pimpleFoam | 1e-4 | smoke test |
| [`pitzDaily-110k`](../../tree/pitzDaily-110k) | 110 025 | pimpleFoam | 5e-6 | small cards |
| [`pitzDaily-1M`](../../tree/pitzDaily-1M) | 990 225 | pimpleFoam | 1.5e-6 | **default** |
| [`pitzDaily-12k-backward`](../../tree/pitzDaily-12k-backward) | 12 225 | pimpleFoam | 1e-4 | 2nd-order ddt |

### Capability

| sample | cells | solver | covers |
|---|---|---|---|
| [`kepsilon-pitzDaily`](../../tree/kepsilon-pitzDaily) | 12 225 | simpleFoam | k-epsilon |
| [`komegasst-airfoil`](../../tree/komegasst-airfoil) | 10 720 | simpleFoam | k-omega SST |
| [`realizableke-channel`](../../tree/realizableke-channel) | 10 000 | simpleFoam | realizable k-epsilon |
| [`komegasstlm-flatPlate`](../../tree/komegasstlm-flatPlate) | 17 200 | simpleFoam | k-omega SST-LM transition |
| [`spalartallmaras-airfoil`](../../tree/spalartallmaras-airfoil) | 10 720 | simpleFoam | Spalart-Allmaras |
| [`laminar-mrf-rotCylinders`](../../tree/laminar-mrf-rotCylinders) | 6 400 | simpleFoam | MRF, laminar |
| [`mrf-turbulent-rotCyl`](../../tree/mrf-turbulent-rotCyl) | 6 400 | simpleFoam | MRF, turbulent |
| [`cyclic-taylorCouette`](../../tree/cyclic-taylorCouette) | 48 | simpleFoam | cyclic interfaces |
| [`cyclicami-taylorCouette`](../../tree/cyclicami-taylorCouette) | 48 | simpleFoam | cyclic AMI |
| [`fvoptions-rotorDisk`](../../tree/fvoptions-rotorDisk) | 3 168 | simpleFoam | fvOptions rotorDiskSource |
| [`fvoptions-forces-car`](../../tree/fvoptions-forces-car) | 12 940 | simpleFoam | fvOptions + force coefficients |
| [`forces-motorBike`](../../tree/forces-motorBike) | 1 280 | simpleFoam | external aero, forces |

Add one with `./add_sample.sh` — it builds the case, runs it, and refuses to publish anything that diverges,
understates its memory, or carries coded boundary conditions.
