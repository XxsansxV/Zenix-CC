# Zenix-CC Architecture

Companion to `DESIGN.md`. This document describes how the system is structured in code. If it disagrees with `DESIGN.md` on intent, `DESIGN.md` wins; if it disagrees with the code, fix whichever is wrong in the same PR.

## 1. System layers

```
+--------------------------------------------------------------+
| Userland: sh, coreutils, netutils, zenixwm, apps             |
+--------------------------------------------------------------+
| libc (C ABI, VM) | posix.lua (native)  | libzenixwin         |
+--------------------------------------------------------------+
|                     SYSCALL INTERFACE                        |
+--------------------------------------------------------------+
| Kernel                                                       |
|  sched | proc | signal | fd | vfs | ipc | tty/pty | time     |
|  net: socket | tcp | udp | icmp | ip | arp | wifi | link     |
|  drivers: console | fb | input | modem | disk | rng | null   |
|  vm: rv32 interpreter (preemptible)                          |
+--------------------------------------------------------------+
| Platform shim (the only code that touches CC APIs)           |
|  term, window, fs, peripheral, os, rednet-free modem access  |
+--------------------------------------------------------------+
| CC:Tweaked / CraftOS-PC                                      |
+--------------------------------------------------------------+
```

**Rule:** only the platform shim (`kernel/platform/`) calls CC global APIs (`fs`, `term`, `peripheral`, `os.pullEvent`, ...). Everything above it uses the shim. This keeps the kernel testable and lets the CraftOS-PC and in-game behaviours be swapped or mocked.

## 2. Repository layout

```
/
  AGENTS.md  DESIGN.md  ARCHITECTURE.md  ROADMAP.md  CONFORMANCE.md (generated)
  startup.lua                 bootstrap, loads kernel
  kernel/
    boot.lua                  module loading order
    platform/                 CC API shim + test mocks
    core/                     log, errno, util, bitops, ringbuffer, event
    sched/                    scheduler, wait queues, timers
    proc/                     process table, sessions, credentials, exec loader
    signal/
    vfs/                      vnode interface, path walk, mounts, perms
    fs/                       hostfs, cfs, tmpfs, procfs, devfs, rom
    dev/                      console, tty, pty, fb, input, modem, null
    ipc/                      pipe, fifo, unix sockets
    net/                      link, wifi, arp, ip, icmp, udp, tcp, dns, dhcp, socket
    vm/                       rv32 core, memory, syscall bridge
    syscall/                  syscall table and argument validation
  lib/
    posix/                    posix.lua (native API)
    libc/                     C library port, headers (built on host)
    zenixwin/                    window client library
  userland/
    sh/  coreutils/  netutils/  zenixwin/  zenixwm/  apps/
  etc/                        default config files (copied to rootfs)
  tools/                      host-side scripts (build, run tests, image tools)
  tests/
    unit/  conformance/  integration/  bench/
  docs/                       dependencies, setup guide, api notes, decisions
```

## 3. Kernel core

### 3.1 Main loop
One top-level coroutine-driven loop in `kernel/sched`:

```
while true do
  run ready processes until each yields or its VM budget is used (bounded by a wall-clock cap)
  deliver pending signals and timers
  event = pull a platform event (with a timeout based on the next timer)
  route the event: modem -> net, key/mouse/touch -> input, timer -> sched, ...
end
```
- The loop must never run longer than the platform's yield limit; use a global time budget per iteration and `os.queueEvent`-style yielding when work remains.
- Events are routed through a single dispatcher with registered handlers, so drivers do not call `pullEvent` themselves.

### 3.2 Processes
```
Process {
  pid, ppid, pgid, sid
  uid, gid, euid, egid, groups
  state        -- READY | RUNNING | SLEEPING | STOPPED | ZOMBIE
  kind         -- "native" | "vm"
  fdtable, cwd, root, umask
  sigmask, sigpending, sighandlers
  exit_status, children
  wait_channel -- what it is blocked on
}
```
Native processes hold a coroutine and an environment table; VM processes hold a CPU state and a memory object.

### 3.3 Syscall ABI
- Native: `local ret, err = coroutine.yield(SYSCALL, name, ...)` wrapped by `posix.lua`, so user code never yields directly.
- VM: the `ecall` instruction carries the syscall number in a register; the bridge converts it to the same table.
- Return convention: success returns values, failure returns `nil, errno` (an integer, with a symbolic table in `kernel/core/errno.lua`). `posix.lua` exposes `errno` for POSIX-style programs.
- All arguments from user space are validated in `kernel/syscall/` before reaching subsystems.

### 3.4 Blocking and wakeups
Blocking syscalls register on a **wait queue** (pipe, socket, tty, child exit, timer). Events and subsystem state changes wake queues. `EINTR` is returned when a signal interrupts a wait unless `SA_RESTART` applies.

### 3.5 Signals
Delivery points: syscall return, wake-up, and VM time-slice boundaries. Default actions and job-control stop/continue are implemented in `kernel/signal/`. Native processes cannot be interrupted while computing between syscalls.

### 3.6 `fork`/`exec`/`spawn`
- VM: `fork` clones CPU state, fd table, and memory; `exec` loads an ELF (RV32) into a fresh address space.
- Native: `posix_spawn`/`spawn` start a new process from a Lua script path; `exec` replaces the current coroutine's program.
- Mixed trees are normal: a native shell can spawn VM programs and vice versa.

## 4. VFS
```
vnode interface (per filesystem):
  lookup(dir, name), create, mkdir, unlink, rmdir, rename, link, symlink, readlink
  open(vnode, flags) -> file object, read, write, seek, truncate, stat, chmod, chown
  readdir, sync, statfs
```
- `kernel/vfs` implements path resolution (`..`, symlink limits, mount crossing, `ELOOP`, `ENAMETOOLONG`), permission checks, and the file table (`struct file` equivalent with offset and flags).
- Filesystems only translate vnode operations to storage.
- `hostfs` maps to the CC `fs` API through the platform shim, with the metadata sidecar documented in `docs/hostfs-format.md`.

## 5. Drivers and devices
- Character devices register with a name, major/minor, and `read/write/ioctl/poll` operations.
- `tty` is split into a **line discipline** (termios: canonical mode, echo, signals from control characters) and a **backend** (console, pty master/slave).
- `fb` exposes: `ioctl` for geometry/palette, `write`/`mmap`-like access (`pwrite` of rows), and a flush call. The backend decides how pixels map to cells (teletext sub-pixels).
- `input` exposes keyboard, pointer, and touch events as fixed-format records readable with `read`/`poll`.
- `modem` drivers expose raw frames to the link layer, not to userland, except through `/dev/net*` for privileged tools.

## 6. Network stack
```
 socket layer  --- sockaddr, fd integration, poll hooks
   |
 tcp / udp / icmp / raw
   |
 ip (routing, fragmentation) <-> arp
   |
 link: interface objects { name, mac, mtu, send(frame), up/down }
   |
 drivers: eth-over-modem (wired), wifi-over-modem (wireless), loopback
```
- Interfaces are registered in a table; routing selects an interface by longest-prefix match.
- The TCP implementation has an explicit state machine object per connection, a retransmit timer, and send/receive buffers with bounded sizes (bounded by memory budgets, see 8).
- WiFi: `wifi` module state machine: `SCANNING -> AUTH -> ASSOC -> CONNECTED`, AP mode with a station table and beacon timer.
- Wire format of frames and WiFi management messages is specified in `docs/net-wire-format.md` (to be written in milestone M6).

## 7. Windowing and graphics

```
 clients --(unix socket, zenixwl protocol)--> compositor --> fb backend --> term / monitor
                                                     ^
                     input devices ------------------+
 zenixwm (tiling policy) is a client with privileged layout authority over the compositor.
```
- **Compositor** (`zenixwin-compositor`): owns outputs, composes surfaces with damage tracking, routes input to the focused surface.
- **Protocol** (`zenixwl`): messages for registry, surface create/destroy, buffer attach, commit, configure, input events, focus, close requests. Spec in `docs/zenixwl-protocol.md`.
- **zenixwm**: container tree (split/tab/stack), workspaces per output, keybinding engine, IPC for scripting/status clients.
- **fb backend**: converts RGB-ish client buffers to palette indices plus teletext characters. Palette allocation policy is a compositor concern (the 16-entry limit).

## 8. Resource budgets
The platform has limited CPU and storage, so each component has an explicit budget, documented in the module header and enforced in code:
- Max time per scheduler iteration, and max VM instructions per slice.
- Per-socket buffer sizes and global packet buffer limits.
- Per-process fd limit (`RLIMIT_NOFILE`) and a memory ceiling for VM processes.
- Log ring buffer size.

## 9. Error handling and logging
- Kernel never throws to user space; errors become errno returns. Internal assertion failures log a message and, if recoverable, kill the offending process with a signal; non-recoverable ones panic with a screen dump.
- `kernel/core/log.lua` provides levels and a ring buffer exposed as `/dev/kmsg`.
- Every kernel module exports `init()` and, where relevant, `shutdown()` and a `selftest()` callable by the test harness.

## 10. Testing hooks
- The platform shim has a **mock implementation** (`kernel/platform/mock.lua`) providing virtual time, a virtual filesystem, and virtual modems connected through a test network, so kernel modules can be tested without a window and multi-node network tests can run deterministically.
- `tools/run-tests.*` runs the unit suite headless in CraftOS-PC and reports pass/fail with exit codes for CI.
- `tests/conformance/` has one test file per POSIX interface or utility, named after the interface.
