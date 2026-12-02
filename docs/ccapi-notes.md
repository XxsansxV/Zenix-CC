# CC:Tweaked and CraftOS-PC API Notes

Per `AGENTS.md` section 3.1, **never guess CC:Tweaked or CraftOS-PC API behaviour**. Every fact
recorded here is backed by a reproducible experiment in both the emulator and the real mod.

- **Reproducible probe script:** [`tests/bench/ccapi_probe.lua`](../tests/bench/ccapi_probe.lua)
- **Emulator baseline:** CraftOS-PC v2.8.3 (`ComputerCraft 1.112.0`, Lua 5.2)
- **Real mod baseline:** Minecraft 1.21.1 + `ComputerCraft 1.122.0` (Lua 5.2), two runs captured in
  [`docs/bench/ccapi-probe-result.txt`](bench/ccapi-probe-result.txt) and
  [`docs/bench/ccapi-probe-result2.txt`](bench/ccapi-probe-result2.txt).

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
1. Attach a monitor and modem(s) to an Advanced Computer, copy repo files (`docs/setup.md` §5.6).
2. Run `tests/bench/ccapi_probe.lua` (~7–10 s including the yield-timeout test).
3. Copy `/ccapi-probe-result.txt` into `docs/bench/ccapi-probe-result.txt`.

---

## 1. Runtime and Clocks

| Property | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| `_HOST` | `ComputerCraft 1.112.0 (CraftOS-PC v2.8.3)` | `ComputerCraft 1.122.0 (Minecraft 1.21.1)` |
| `_VERSION` | `Lua 5.2` | `Lua 5.2` |
| `debug` global | `table` (when `vanilla=false`; **do not use**) | `table` (restricted; **do not use**, per `AGENTS.md` §3.2) |
| `bit32` global | `table` | `table` |
| `periphemu` global | `table` (CraftOS-PC only; **do not use in kernel**) | `nil` |
| 100 `queueEvent`/`pullEventRaw` roundtrips | `epoch_dt_ms=5`, `clock_dt_s=0.005` | `epoch_dt_ms=14–18`, `clock_dt_s=0.000` / `0.050` |

**Implications:**
- `os.clock()` in real CC:Tweaked advances in **50 ms (20 Hz / 1 Minecraft tick)** steps, whereas
  `os.epoch("utc")` has 1 ms resolution. Use `epoch_ms()` for sub-tick timing/benchmarks.
- Never rely on `periphemu` or `debug` in kernel/userland code.

---

## 2. Yield Limits

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| Tight `while true` inside `pcall` | Throws `Too long without yielding`, catchable by `pcall`. Triggered at `dt_ms=1983` with `abortTimeout=2000`; default `global.json` has `abortTimeout=17000` (17 s). | Throws `Too long without yielding`, catchable by `pcall`. Triggered at **`dt_ms=7088–7093` (~7.1 s)** across two runs. |
| Recovery after catching timeout | Immediate `os.queueEvent` + `os.pullEventRaw` recovers cleanly. | Immediate `os.queueEvent` + `os.pullEventRaw` recovers cleanly (script continued and completed all remaining tests). |

**Implication:** Every kernel loop and VM time slice must stay well below the real ~7 s yield
limit (budgeted slices of a few tens of milliseconds; never rely on CraftOS-PC's 17 s default).

---

## 3. Filesystem (`fs`) Attributes, Semantics, and Quota

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| `fs.getCapacity("/")` | Host filesystem size (`3775897600` B); does **not** enforce `computerSpaceLimit` by default. | `1000000` bytes (default 1 MB server quota). |
| `fs.getFreeSpace("/")` | Host filesystem free space (`3760607232` B). | `997137` bytes (enforced against quota). |
| `fs.attributes(path)` keys | `created` (ms), `isDir` (bool), `isReadOnly` (bool), `modification` (ms), `modified` (ms), `size` (bytes). | Identical keys & types (`created`, `isDir`, `isReadOnly`, `modification`, `modified`, `size`). |
| `fs.delete(missing)` | Succeeds (`ok=true`). | Succeeds (`ok=true`). |
| `fs.makeDir(existing_dir)` | Succeeds / idempotent (`ok=true`). | Succeeds / idempotent (`ok=true`). |
| `fs.makeDir(existing_file)` | Throws (`File exists`). | Throws (`File exists`). |
| `fs.move(src, existing)` | Throws (`File exists`). | Throws (`File exists`). |
| `fs.copy(src, existing)` | Throws (`File exists`). | Throws (`File exists`). |
| `fs.combine("/a/b/..", "c")` | `"a/c"`. | `"a/c"`. |
| Binary `rb` handle `read`/`readAll`/`seek` | `read(n)` -> `nil` at EOF; **`readAll()` -> `nil` at EOF**; `seek("set", 1)` -> `1`, `seek("end", 0)` -> `5`. | `read(n)` -> `nil` at EOF; **`readAll()` -> `""` (empty string) at EOF**; `seek("set", 1)` -> `1`, `seek("end", 0)` -> `5`. |
| Quota exhaustion (`wb` write past `free_space`) | Skipped (host free space > 4 MiB). | `h.write()` **throws `"Out of space"`** (at `wrote=995328` of `free_before=995637`); `final_size=995328`; subsequent `flush()` and `close()` succeed (`ok=true`). |

**Implications:**
- **Emulator vs real mod difference #1 (`readAll` at EOF):** CraftOS-PC returns `nil`, real
  CC:Tweaked returns `""`. `kernel/platform/cc.lua` normalizes this via `raw.readAll() or ""`.
- **Quota error handling:** Because `raw.write()` throws `"Out of space"` in real CC:Tweaked,
  `kernel/platform/cc.lua`'s `h.write()` must wrap `raw.write()` in `pcall` and map `"Out of space"`
  to `"ENOSPC"` (follow-up fix for `kernel/platform/cc.lua`).

---

## 4. Modems and Channel Limits

| Experiment | CraftOS-PC v2.8.3 (verified, `periphemu` wired) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified, wired `back`) |
|---|---|---|
| Max open channels per modem | `128` (129th `open()` throws `Too many open channels`). | `128` (129th `open()` throws `Too many open channels`). |
| Invalid channels (`-1`, `65536`) | Throws `bad argument #1 (channel out of range)`. | Throws `Expected number in range 0-65535`. Valid range: `0..65535`. |
| Self-receive (`transmit` on own open channel) | `false`. | `false` (modem does not hear its own transmission). |
| Peer delivery `distance` (wired vs wireless) | `0` (`number`) between two `periphemu` wired modems on one computer. | Verified in **M0-08** (`docs/bench/modem-spike.md`): **wired** reports Euclidean block distance as a `number` (e.g. `7`); **wireless** reports exact float Euclidean distance as a `number` (e.g. `5`, `27.018512172212592`). |

---

## 5. Terminal and Monitor Sizes

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| Default computer terminal (`term.getSize()`) | `51x19` chars (`102x57` 2x3 sub-pixels), `isColor=true`, `term.blit` present. | `isColor=true`, `term.blit` present (`82x40` when run redirected to 8x6 monitor at scale 1.0). |
| Default `colors.white` RGB (`term.getPaletteColor`) | `0.94, 0.94, 0.94` (`0xF0F0F0`). | `0.94, 0.94, 0.94` (`0xF0F0F0`). |
| Monitor sizes (8x6 max-size monitor, `monitor_0`) | **CraftOS-PC quirk:** `periphemu.create(side, "monitor")` hangs under `--headless`. | `isColor=true`:<br>• `scale=0.5`: `164x81` chars (**`328x243` sub-px**)<br>• `scale=1.0`: `82x40` chars (`164x120` sub-px)<br>• `scale=2.0`: `41x20` chars (`82x60` sub-px)<br>• `scale=3.0`: `27x13` chars (`54x39` sub-px)<br>• `scale=4.0`: `21x10` chars (`42x30` sub-px)<br>• `scale=5.0`: `16x8` chars (`32x24` sub-px) |

---

## 6. Teletext Drawing Characters (`128`..`159`)

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| `term.blit` with all 32 chars `128..159` | `ok=true, err=nil` (`count=32`). | `ok=true, err=nil` (`count=32`). |

**Encoding note (CC:Tweaked 2x3 teletext block characters):**
Each character cell holds a 2-column x 3-row grid of sub-pixels:
- Bit 0 (`1`): top-left, Bit 1 (`2`): top-right
- Bit 2 (`4`): mid-left, Bit 3 (`8`): mid-right
- Bit 4 (`16`): bottom-left, Bit 5 (implicit): bottom-right
- Because only 32 glyphs (`128..159`) exist for 64 patterns, when bit 5 (bottom-right) is `1`,
  invert bits `0..4` (`bit32.bxor(mask, 0x1F)`) and swap foreground and background colours.
  Visual correctness and FPS will be measured in **M0-07**.

---

## 7. Event Queue Behaviour

| Experiment | CraftOS-PC v2.8.3 (verified) | Real CC:Tweaked 1.122.0 / MC 1.21.1 (verified) |
|---|---|---|
| FIFO order (`os.queueEvent` x3) | `1,2,3` (strict FIFO). | `1,2,3` (strict FIFO). |
| Queue depth cap (512 events + sentinel) | All `512` received + sentinel (`received=512`, `sentinel_received=true`; also verified `1024`). CraftOS-PC does not enforce CC:Tweaked's cap. | **Hard cap at `256` events** (`received=256`, `first=1`, `last=256`, `sentinel_received=false`). Events #257+ are silently tail-dropped. |
| `os.startTimer(0)` vs `os.queueEvent` | `queued -> timer(0)`. | `queued -> timer(0)`. |

**Implication:** Real CC:Tweaked silently drops events beyond 256 queued entries. The M1 event
dispatcher and M6 network driver must drain the platform event queue every scheduler iteration
and never leave bursts of >256 unhandled events pending.
