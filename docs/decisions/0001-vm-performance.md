# 0001 - VM performance gate (RV32I interpreter spike)

Status: proposed (awaiting real-game Minecraft 1.21.1 + CC:Tweaked measurements and human go/no-go)
Task: M0-06
Date: 2026-12-01
Author: Antigravity (emulator baseline; real-mod numbers pending human run)

## Context
`DESIGN.md` section 4.2 specifies a preemptible RV32IM emulator written in Lua to run compiled C
programs (Tier T2) with true `fork()`. `DESIGN.md` section 4.3 identifies VM speed inside
CC:Tweaked's Cobalt Lua VM as a critical risk and requires a benchmark spike in M0 before M5
begins.

To measure baseline performance without guessing, we built a minimal RV32I interpreter and three
verified RV32I machine-code workloads in `tests/bench/rv32_bench.lua` (runnable via
`tests/bench/run_rv32_bench.lua`):

- `alu_sum`: tight integer accumulation + countdown branch (`ADD`, `ADDI`, `BNE`; 600,003 insns).
- `mem_sweep`: 256-word RAM fill + 400-round read/sum (`SW`, `LW`, `ADDI`, `ADD`, `BLT`, `BNE`;
  514,629 insns).
- `xorshift32`: 100,000-iteration bitwise PRNG (`SLLI`, `SRLI`, `XOR`, `ADDI`, `BNE`; 800,002
  insns).

Each workload is executed in budgeted slices of 10,000 instructions with cooperative yields via
`kernel/platform/` (`queue`/`pull`) between slices, in two modes:

1. `interpret`: fetch 32-bit word and decode fields on every instruction.
2. `decoded_cache`: decode each PC once into a cached Lua table and execute from cache.

## Measured results

### CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, native C Lua 5.2)

Command:
```bash
craftos --headless -d /tmp/zx-rv32 --mount-ro zenix=$PWD \
  --script tests/bench/run_rv32_bench.lua
```

Two consecutive runs (Linux host, slice budget = 10,000 instructions, all results verified `PASS`):

| Workload | Mode | Instructions | Slices | Run 1 (ms / kIPS) | Run 2 (ms / kIPS) |
|---|---|---:|---:|---:|---:|
| `alu_sum` | `interpret` | 600,003 | 61 | 662 ms / 906.3 kIPS | 670 ms / 895.5 kIPS |
| `mem_sweep` | `interpret` | 514,629 | 52 | 548 ms / 939.1 kIPS | 547 ms / 940.8 kIPS |
| `xorshift32` | `interpret` | 800,002 | 81 | 813 ms / 984.0 kIPS | 766 ms / 1,044.4 kIPS |
| `alu_sum` | `decoded_cache` | 600,003 | 61 | 237 ms / 2,531.7 kIPS | 149 ms / 4,026.9 kIPS |
| `mem_sweep` | `decoded_cache` | 514,629 | 52 | 289 ms / 1,780.7 kIPS | 163 ms / 3,157.2 kIPS |
| `xorshift32` | `decoded_cache` | 800,002 | 81 | 427 ms / 1,873.5 kIPS | 233 ms / 3,433.5 kIPS |

Observations from CraftOS-PC:
- Naive `interpret` runs at ~0.9–1.0 MIPS.
- Simple per-PC `decoded_cache` runs at ~1.8–4.0 MIPS (~2x–4x speedup) without any Lua code
  generation (`load`) yet.
- CraftOS-PC uses a native C Lua 5.2 VM, which is substantially faster than CC:Tweaked's JVM-based
  Cobalt VM; **CraftOS-PC numbers alone cannot decide M5.**

### Real Minecraft 1.21.1 + CC:Tweaked (Cobalt JVM)

Status: **PENDING (human real-game run required)**.

Steps to reproduce in-game (see `docs/setup.md` section 5):
1. Copy the repository files to an in-game Advanced Computer's directory.
2. Run `tests/bench/run_rv32_bench.lua` (or pass smaller counts if Cobalt is very slow, e.g.
   `tests/bench/run_rv32_bench.lua 50000 100 25000 5000`).
3. Record the table from `/rv32-bench-result.txt` below along with Minecraft version, mod loader,
   CC:Tweaked version, and host CPU/JVM info.

| Workload | Mode | Instructions | Slices | Elapsed (ms) | Speed (kIPS) | Verified |
|---|---|---:|---:|---:|---:|---|
| `alu_sum` | `interpret` | pending | - | - | - | - |
| `mem_sweep` | `interpret` | pending | - | - | - | - |
| `xorshift32` | `interpret` | pending | - | - | - | - |
| `alu_sum` | `decoded_cache` | pending | - | - | - | - |
| `mem_sweep` | `decoded_cache` | pending | - | - | - | - |
| `xorshift32` | `decoded_cache` | pending | - | - | - | - |

## Decision (proposed — pending real-game numbers)
To be finalized by a human **(H: go/no-go for M5)** once the real Minecraft 1.21.1 + CC:Tweaked
table above is populated:

- **Go (pure Lua VM, with decoded cache / block translation):** if real-mod `decoded_cache`
  reaches enough throughput for interactive C utilities (rough target: >= ~100–200 kIPS, or
  promising enough that `load()`-based basic-block translation in M5-06 closes the gap).
- **Optimize / block-translate first:** if real-mod `decoded_cache` is marginal (~20–100 kIPS),
  prototype `load()`-compiled basic blocks before committing to the full M5 C ABI / musl port.
- **Companion mod or descope T2:** if real-mod throughput is too slow even with block translation
  (< ~20 kIPS) or hits Cobalt GC/memory limits, choose between `DESIGN.md` section 4.3 option 2
  (companion mod peripheral) or option 3 (descope T2 to native Lua POSIX).

## Alternatives considered
1. **Pure Lua RV32IM interpreter + decoded cache / `load()` block translator** (`DESIGN.md` 4.3.1):
   Zero extra mod dependencies; runs on any vanilla CC:Tweaked 1.21.1 server.
2. **Companion Minecraft mod providing a native RV32 peripheral** (`DESIGN.md` 4.3.2):
   Near-native speed, but adds a custom Java mod dependency we must build and maintain.
3. **Descope T2 (no C ABI / VM; Lua-only POSIX)** (`DESIGN.md` 4.3.3):
   Simplest, but gives up unmodified C programs and true `fork()`.

## Verified / not verified
- **Verified (CraftOS-PC v2.8.3):**
  - `tools/run-tests` passes all 54 unit tests, including 6 RV32I correctness/budget tests in
    `tests/unit/bench/rv32_bench_test.lua`.
  - `tests/bench/run_rv32_bench.lua` ran twice in CraftOS-PC headless; all 6 workload/mode pairs
    verified `PASS`.
- **Not verified:**
  - Real Minecraft 1.21.1 + CC:Tweaked (Cobalt) benchmark run (tracked above; required before
    marking M0-06 `[x]` and before starting M5).

## Consequences
- `M0-06` remains open (`[ ]`) in `ROADMAP.md` until the real-game table is filled in and a human
  updates this note's status from `proposed` to `accepted`.
- `tests/bench/rv32_bench.lua` gives M5-02 and M5-06 a reproducible baseline to compare against.
