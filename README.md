# brae-bench

Benchmark samples for [brae](https://github.com/simd-ai/brae), one per branch. Run one with
`brae benchmark <sample>`, or `brae benchmark` for the default — brae pulls the branch, caches it, and writes
`brae-benchmark.json`.

| sample | cells | `deltaT` | |
|---|---|---|---|
| [`pitzDaily-12k`](../../tree/pitzDaily-12k) | 12 225 | 1e-4 | smoke test |
| [`pitzDaily-110k`](../../tree/pitzDaily-110k) | 110 025 | 5e-6 | small cards |
| [`pitzDaily-1M`](../../tree/pitzDaily-1M) | 990 225 | 1.5e-6 | **default** |
