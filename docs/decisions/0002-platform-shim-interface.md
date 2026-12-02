# 0002 - Platform shim interface

Status: accepted (task M0-04). Note: `0001` is reserved for the VM performance decision (M0-06).

## Context
`AGENTS.md` 3.2 and `ARCHITECTURE.md` 1 say only `kernel/platform/` touches CC globals. The kernel
needs a stable interface it can run against either real CC (`cc.lua`) or a deterministic mock
(`mock.lua`, virtual time, virtual fs, virtual modems).

## Decision
`kernel/platform/init.lua` holds the active backend: `platform.get()` (defaults to `cc`),
`platform.set(backend)`, `platform.reset()`. A backend is a table with:

| Field | Meaning |
|---|---|
| `clock()` | monotonic seconds (float) |
| `epoch_ms()` | wall clock, integer milliseconds |
| `start_timer(seconds)` / `cancel_timer(id)` | timers; fire as event `"timer", id` |
| `pull()` | next event `name, ...`. Real: blocks. Mock: returns `nil` when nothing is pending |
| `queue(name, ...)` | enqueue an event |
| `fs.*` | `exists is_dir list size open make_dir delete move copy free_space capacity` |
| `modem.list()` / `modem.get(name)` | modem names / modem object |
| `console.write(text) size() clear()` | minimal text output |
| `info()` | platform metadata `{ host, lua_version, is_color, has_bit32, keys }` (M1-02 / M1-08) |

Conventions:
- Failures return `nil, reason` where `reason` is a symbolic errno **name** string
  (`"ENOENT"`, `"EEXIST"`, `"EISDIR"`, `"ENOTDIR"`, `"ENOSPC"`, `"EBADF"`, `"EINVAL"`, `"EMFILE"`,
  `"EACCES"`, `"EIO"`). `kernel/core/errno.lua` (M1-01) maps names to numbers. The shim never
  throws for expected failures.
- File handles are binary: modes `"r"`, `"w"`, `"a"` only. Handle fields (plain functions, no
  `self`): `read(n)` (string, or `nil` at EOF), `read_all()` (string, `""` at EOF),
  `write(s)`, `seek(whence, offset)` (`"set"|"cur"|"end"`, returns new position), `flush()`,
  `close()`.
- `delete` of a missing path succeeds; `make_dir` is recursive and idempotent; opening for
  write creates missing parent directories; `move`/`copy` fail with `EEXIST` if the destination
  exists and `ENOENT` if its parent is missing.
- Modem object: `is_wireless() open(ch) close(ch) is_open(ch) close_all() transmit(ch, reply, msg)`.
  Received frames arrive as event `"modem_message", name, channel, reply_channel, message, distance`.
- The mock adds test controls under `platform.mock` (advance time, add modems, read console);
  kernel code must never use `platform.mock`.

## Verified in CraftOS-PC v2.8.3
The fs contract is tested against both backends (`tests/unit/platform/fs_contract.lua`). The
following were established by an ad-hoc experiment and are NOT in the automated tests: fs behaviours above (delete missing, recursive/idempotent `makeDir`, parent creation on write
open, move onto existing fails, `readAll` at EOF returns nil), 128-channel modem limit, a modem
does not receive its own transmission.

## Not yet verified (tracked for M0-05, real game)
Real-mod modem `distance` value for wired modems, wireless range semantics (the mock uses the
sender's range only), behaviour when the storage quota is exceeded, and every item above in the
real CC:Tweaked mod.

## Consequences
Kernel modules depend only on this table. Adding a capability (monitors, disks) is a new field
plus a note here.
