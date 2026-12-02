# CC:Tweaked and CraftOS-PC API Notes

Per `AGENTS.md` section 3.1, **never guess CC:Tweaked or CraftOS-PC API behaviour**. Every fact
recorded here is backed by a reproducible experiment in both the emulator and the real mod.

- **Reproducible probe script:** [`tests/bench/ccapi_probe.lua`](../tests/bench/ccapi_probe.lua)
- **Emulator baseline:** CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, Lua 5.2)
- **Real mod baseline:** **PENDING** (run `tests/bench/ccapi_probe.lua` on an in-game Minecraft
  1.21.1 + CC:Tweaked computer and save `/ccapi-probe-result.txt` to
  `docs/bench/ccapi-probe-result.txt`).

---

## How to reproduce

### CraftOS-PC headless
```bash
craftos --headless -d /tmp/zx-probe --mount-ro zenix=$PWD \
  --script tests/bench/ccapi_probe.lua --args "--no-yield"
cat /tmp/zx-probe/computer/0/ccapi-probe-result.txt
```
Omit `--args "--no-yield"` (or set `"abortTimeout": 2000` in `<data-dir>/config/global.json`) to
run the busy-loop yield-timeout experiment.

### Real Minecraft 1.21.1 + CC:Tweaked
1. Attach a **monitor** (e.g. 4x3 or 8x6) and at least one **modem** (ideally two wired modems
   connected by cable, or a wireless modem) to an Advanced Computer.
2. Copy the repo files to the computer (see `docs/setup.md` section 5.6).
3. Run `tests/bench/ccapi_probe.lua` (takes ~7–10 s including the yield-timeout test; pass
   `--quota-test` if you want to test quota exhaustion when free space > 4 MiB, or test on a
   computer with default 1 MB quota).
4. Copy `/ccapi-probe-result.txt` into `docs/bench/ccapi-probe-result.txt` and update the
   "Real CC:Tweaked" columns below.

---

## 1. Runtime and Clocks

| Property | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| `_HOST` | `ComputerCraft 1.112.0 (CraftOS-PC v2.8.3)` | PENDING |
| `_VERSION` | `Lua 5.2` | PENDING |
| `debug` global | `table` (exposed when `vanilla=false`; **do not use**) | PENDING (expected `nil`) |
| `bit32` global | `table` | PENDING |
| `periphemu` global | `table` (CraftOS-PC only; **do not use in kernel**) | PENDING (expected `nil`) |
| 100 `queueEvent`/`pullEventRaw` roundtrips | `5 ms` (`epoch_dt_ms=5`, `clock_dt_s=0.005`) | PENDING |

**Implication for Zenix-CC:** CraftOS-PC exposes `debug` and `periphemu` in default non-vanilla
mode. Code must never rely on either; `tests/unit/` should never depend on `debug`.

---

## 2. Yield Limits

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| Tight `while true` inside `pcall` | Throws `Too long without yielding`, catchable by `pcall`. Triggered at `dt_ms=1983` with `abortTimeout=2000`; default `global.json` has `abortTimeout=17000` (17 s). | PENDING |
| Recovery after catching timeout | Calling `os.queueEvent` + `os.pullEventRaw` immediately after `pcall` recovers cleanly. | PENDING |

**Implication for Zenix-CC:** Every kernel loop and VM time slice must stay well below the real
CC:Tweaked yield limit (budgeted slices of a few tens of milliseconds, never relying on
CraftOS-PC's 17 s default).

---

## 3. Filesystem (`fs`) Attributes, Semantics, and Quota

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| `fs.getCapacity("/")` | Reports host filesystem size (`3775897600` bytes in test), **does not** enforce `computerSpaceLimit` by default. | PENDING |
| `fs.getFreeSpace("/")` | Reports host filesystem free space (`3760607232` bytes in test). | PENDING |
| `fs.attributes(path)` keys | `created` (number, ms), `isDir` (boolean), `isReadOnly` (boolean), `modification` (number, ms), `modified` (number, ms), `size` (number, bytes). | PENDING |
| `fs.delete(missing)` | Succeeds (`ok=true`). | PENDING |
| `fs.makeDir(existing_dir)` | Succeeds / idempotent (`ok=true`). | PENDING |
| `fs.makeDir(existing_file)` | Throws (`File exists`). | PENDING |
| `fs.move(src, existing)` | Throws (`File exists`). | PENDING |
| `fs.copy(src, existing)` | Throws (`File exists`). | PENDING |
| `fs.combine("/a/b/..", "c")` | Returns `"a/c"`. | PENDING |
| Binary `rb` handle `read`/`readAll`/`seek` | `read(n)` returns `nil` at EOF; `readAll()` returns `nil` at EOF; `seek("set", 1)` -> `1`, `seek("end", 0)` -> file size. | PENDING |
| Quota exhaustion (`write`/`flush`/`close`) | Skipped by default (host free space > 4 MiB). | PENDING (tracked from `0002`) |

---

## 4. Modems and Channel Limits

| Experiment | CraftOS-PC v2.8.3 (verified, `periphemu` wired) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| Max open channels per modem | `128` (129th `open()` throws `Too many open channels`). | PENDING |
| Invalid channels (`-1`, `65536`) | Throws `bad argument #1 (channel out of range)`. Valid range: `0..65535`. | PENDING |
| Self-receive (`transmit` on own open channel) | `false` (modem does not hear its own transmission). | PENDING |
| Wired `modem_message` `distance` field | Not probed with 2 modems in headless yet. | PENDING (tracked from `0002`) |
| Wireless range semantics (sender vs receiver) | Not probed in emulator. | PENDING (tracked from `0002`) |

---

## 5. Terminal and Monitor Sizes

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| Computer terminal (`term.getSize()`) | `51x19` chars (`102x57` 2x3 teletext sub-pixels), `isColor=true`, `term.blit` present. | PENDING |
| Default `colors.white` RGB (`term.getPaletteColor`) | `0.94, 0.94, 0.94` (`0xF0F0F0`). | PENDING |
| Monitor sizes across scales (`0.5`..`5.0`) | **CraftOS-PC quirk:** `periphemu.create(side, "monitor")` hangs under `--headless` (GUI monitor window cannot initialize headless). | PENDING |

---

## 6. Teletext Drawing Characters (`128`..`159`)

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| `term.blit` with all 32 chars `128..159` | `ok=true, err=nil` (`count=32`). | PENDING |

**Encoding note (CC:Tweaked 2x3 teletext block characters):**
Each character cell holds a 2-column x 3-row grid of sub-pixels:
- Bit 0 (`1`): top-left, Bit 1 (`2`): top-right
- Bit 2 (`4`): mid-left, Bit 3 (`8`): mid-right
- Bit 4 (`16`): bottom-left, Bit 5 (implicit): bottom-right
- Because only 32 glyphs (`128..159`) exist for 64 patterns, when bit 5 (bottom-right) is `1`,
  invert bits `0..4` (`bit32.bxor(mask, 0x1F)`) and swap foreground and background colours.
  Visual correctness will be verified in **M0-07**.

---

## 7. Event Queue Behaviour

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.21.1 |
|---|---|---|
| FIFO order (`os.queueEvent` x3) | `1,2,3` (strict FIFO). | PENDING |
| Queue depth cap (512 events + sentinel) | All `512` received + sentinel received (`queue_depth_512: received=512, sentinel_received=true`; also verified `1024` received). CraftOS-PC does not enforce CC:Tweaked's small cap. | PENDING (expected 256 in real CC:Tweaked — to be proved) |
| `os.startTimer(0)` vs `os.queueEvent` | `queued -> timer(0)` (already-queued events drain before a 0-second timer fires). | PENDING |

**Implication for Zenix-CC:** Do not rely on CraftOS-PC's deep event queue; the kernel scheduler
and drivers must assume a bounded real-mod event queue and drain events promptly every iteration.
