# Zenix-CC Design Specification

> **Zenix-CC** (from *Zenith* + *Nix*). Licensed under the GNU General Public License v3.0 (see `LICENSE`).
> Status: draft v0.1. Target: CC:Tweaked on Minecraft 1.21.1, developed and tested in CraftOS-PC.

## 1. Goals and non-goals

### Goals
1. A Unix-like operating system for ComputerCraft (CC:Tweaked) computers that targets **POSIX / Single UNIX Specification conformance** (POSIX.1-2024 / SUSv5 as the reference; see section 3).
2. **Full TCP/IP networking** between ComputerCraft computers, over wired and wireless modems, including a **WiFi-style** layer (SSIDs, access points, association, authentication) on top of wireless modems.
3. **Graphics**: a framebuffer device, a windowing system, and a **tiling window manager**.
4. A project that many humans and AI agents can work on in parallel through git, with a test suite that runs in CraftOS-PC.

### Non-goals (for now)
- Talking to the real internet (a gateway can be a later optional milestone).
- Linux binary compatibility. We target the POSIX interface, not the Linux ABI.
- Security against a determined attacker. See section 9 for what the isolation model does and does not give you.
- Multi-core or multi-computer single-system-image behaviour. One computer is one machine.

## 2. Platform constraints and what they force

These are the facts about CC:Tweaked that shape every other decision. Agents must verify any API detail against the CC:Tweaked documentation or an in-emulator test rather than trusting memory (see `AGENTS.md`).

| Constraint | Consequence for the design |
|---|---|
| Lua runs inside a sandboxed VM (Cobalt, roughly Lua 5.1 with some later features). There is no native code and no `debug` library for user programs. | No preemption of ordinary Lua code and no `debug.sethook`. Isolation and preemption have to come from somewhere else (see 4). |
| Each computer is a single coroutine-based event loop. A program that does not yield for several seconds is killed. | The kernel must yield regularly, with a hard CPU-budget discipline in every loop. |
| Coroutines cannot be cloned. | `fork()` cannot be implemented for plain Lua programs. See 4. |
| The filesystem has no owners, modes, symlinks, or hard links, and has a per-computer space quota (server configurable). | The VFS adds its own inode metadata layer. Storage size is a project risk and a server-config requirement. |
| Networking is modems: transmit a value on a numeric channel and receive `modem_message` events. Wireless range is limited, wired uses cable networks. Limited open channels per modem. | Ethernet-like framing is built on modem messages. WiFi is a software layer over the wireless modem. |
| Text terminal with a fixed character grid (small on a computer, larger on monitors), a 16-entry palette settable to any RGB, and teletext characters that give 2x3 sub-pixels per cell. Pixel graphics modes exist only in CraftOS-PC, not in the mod. | Portable graphics = teletext sub-pixel framebuffer. A CraftOS-PC pixel backend is dev-only. |
| Input arrives as events: keys, characters, mouse on the computer terminal, touch on monitors. | The input layer normalizes both into a single pointer/keyboard model. |

Mods and server config changes are allowed. See section 12 for what is worth considering.

## 3. What "1:1 Unix specification" means here

Literal 1:1 conformance is a long-term target, not a single feature. We define it as tiers, and each tier has a measurable exit test.

| Tier | Scope | Measured by |
|---|---|---|
| **T0 - Kernel semantics** | Process, signal, file descriptor, pipe, pty, filesystem, and socket *semantics* implemented in the kernel with POSIX behaviour and errno values. | Kernel unit tests (Lua). |
| **T1 - Lua POSIX API** | A `posix` Lua library exposing the POSIX.1 system interfaces (`open`, `read`, `waitpid`, `sigaction`, `socket`, ...) to native Lua programs. | Per-function tests with a conformance matrix. |
| **T2 - C ABI** | Real C programs compiled with a cross toolchain and a libc (musl-based port) run unmodified, with **true `fork()`**. | Open POSIX Test Suite and compiled-program tests. |
| **T3 - Shell and utilities** | POSIX shell (`sh`) and the standard utilities (`ls`, `cp`, `grep`, `sed`, `awk`, `find`, `make`, ...). | Utility conformance tests, scripts from the Open POSIX tests where applicable. |

Rules:
- A conformance matrix (`CONFORMANCE.md`, generated) lists every POSIX interface and utility with status: `done`, `partial`, `stub (returns ENOSYS)`, `not planned`, and the reason.
- Anything not implementable on this platform is recorded as a documented deviation, not silently skipped.
- Behaviour is decided by the spec text, not by Linux habit. When the spec and Linux differ, the spec wins unless the team records an exception.

## 4. Execution model

Because Lua cannot be preempted or cloned, Zenix-CC has **two process types** behind one kernel interface.

### 4.1 Native Lua processes (cooperative)
- Each process is a coroutine running Lua code in a restricted environment that only exposes the `posix` library.
- Syscalls are made by yielding a request to the kernel. Blocking calls park the coroutine until the event arrives.
- Signals are delivered at syscall boundaries (and at wake-up). A process that never makes a syscall cannot be interrupted; that is a documented limitation of this process type.
- `fork()` is **not supported** for native processes. They use `posix_spawn()` / `spawn()` and `exec`-style replacement. This is the one deliberate POSIX deviation, restricted to this process type.
- Used for: the shell, system daemons, the window manager, utilities written in Lua.

### 4.2 VM processes (preemptive, true fork)
- A RISC-V (RV32IM, `A` and `C` later if profiling says so) emulator written in Lua runs compiled C programs.
- Preemption is by instruction budget per time slice, so the VM can be interrupted and scheduled fairly.
- Process memory is a Lua-side memory structure owned by the VM, so `fork()` is a memory copy (copy-on-write optimization later).
- The syscall layer for VM processes is the kernel syscall table, reached through `ecall`.
- Used for: the C ABI tier (T2), compiled utilities, third-party software.

### 4.3 Performance gate (critical risk)
Emulating RISC-V inside Lua inside Cobalt may be very slow. **Milestone M0 includes a benchmark spike.** If the VM cannot reach an acceptable speed for interactive programs (shell, simple utilities), the options are:
1. Optimize (block translation to Lua source via `load`, caching decoded blocks).
2. Use a companion mod that provides a native-speed emulator as a peripheral (section 12).
3. Descope T2 to "bytecode-level POSIX via Lua only".

The decision is recorded as a design decision before M5 begins.

## 5. Kernel overview

Subsystems (details in `ARCHITECTURE.md`):

- **Boot**: `startup.lua` loads the kernel, mounts the root filesystem, starts `init`.
- **Scheduler**: round-robin over runnable processes; cooperative for native, budgeted for VM; priority/nice supported.
- **Process model**: PIDs, process groups, sessions, controlling terminals, `wait`, exit statuses, orphan reparenting to `init`.
- **Signals**: POSIX signal sets, masks, handlers, default actions, job control (`SIGTSTP`, `SIGCONT`).
- **File descriptors**: per-process fd table, `dup`, `dup2`, `fcntl`, close-on-exec, `select`/`poll`.
- **IPC**: pipes, FIFOs, Unix-domain sockets, POSIX message queues and semaphores (later), shared memory (VM processes only).
- **VFS**: mount table, path resolution with symlinks, permissions, inodes (section 6).
- **Devices**: `/dev/tty*`, `/dev/pts/*`, `/dev/null`, `/dev/zero`, `/dev/random`, `/dev/fb*`, `/dev/input/*`, `/dev/net*`, `/dev/disk*`.
- **Terminal subsystem**: termios line discipline, ptys, virtual consoles.
- **Time**: wall clock from the Minecraft/`os.epoch` clocks, monotonic clock, timers, `nanosleep`, `alarm`.
- **Users and groups**: `/etc/passwd`, `/etc/group`, uid/gid and permission checks in the kernel.

## 6. Filesystem design

The CC filesystem has no Unix metadata, so the VFS owns it.

- **Phase 1 (`hostfs`)**: a mount type that stores file data as ordinary CC files and keeps inode metadata (mode, uid, gid, times, link count, symlink target) in a sidecar metadata store. Simple, debuggable, works with the in-game disk drive and `fs` API.
- **Phase 2 (`cfs`)**: a real inode-and-block filesystem stored in one image file (accessed through binary file handles with seek), giving true hard links, atomic rename semantics, and sane quotas. Mountable from a disk drive.
- Other mounts: `procfs` (`/proc`), `devfs` (`/dev`), `tmpfs` (RAM), `rom` (read-only, from the computer's ROM or a read-only mount).
- All of them implement one internal `vnode` interface, so POSIX semantics live in the VFS layer, not in each filesystem.
- **Storage**: the default per-computer quota is small. The project requires the server (or the singleplayer config) to raise it; this is documented in the setup guide and checked at boot with a warning.

## 7. Networking

### 7.1 Layers
```
 Sockets (BSD/POSIX)  - AF_INET, AF_UNIX, SOCK_STREAM/DGRAM/RAW
 TCP | UDP | ICMP
 IPv4 (+ARP) , IPv6 later
 Link layer: Ethernet-like frames
 Device: wired modem | wireless modem | loopback
 WiFi layer (wireless only): scan, associate, authenticate, AP mode
```

### 7.2 Link layer
- Frames are encoded as Lua strings (or small tables) with a fixed header: destination MAC, source MAC, EtherType, payload. MACs are derived from the computer ID and modem side (configurable).
- All frames use a reserved modem channel (plus per-purpose channels if needed). Unicast filtering by MAC is done in software. Wireless modems naturally behave like a shared radio medium (broadcast within range).
- Because open channels per modem are limited, the design avoids one channel per host.
- MTU is configurable (default 1500) so fragmentation and path MTU behave like real networks.

### 7.3 WiFi layer
- **Infrastructure mode**: a computer in AP mode broadcasts beacons carrying an SSID; stations scan, associate, authenticate, then exchange data frames through the AP. **Ad hoc** mode is optional later.
- Authentication: open and a pre-shared-key mode. The key exchange uses hashes implemented in Lua. **It is not secure against real attackers** (the Minecraft server operator can read everything); it exists to model the behaviour.
- Signal strength: the modem event provides distance, which can drive a simulated RSSI, roaming decisions, and range-based connectivity.

### 7.4 IP stack
Implemented as a kernel module in Lua:
- ARP, IPv4 (fragmentation and reassembly), ICMP (echo, errors, `ping`, `traceroute`), UDP, TCP (state machine, retransmission, congestion control, window scaling later), DNS stub resolver and a simple DNS server, DHCP client and server, routing table, simple firewall hooks later.
- Loopback interface (`127.0.0.1`).
- Socket API: `socket`, `bind`, `listen`, `accept`, `connect`, `send/recv`, `sendto/recvfrom`, `getsockopt/setsockopt`, `shutdown`, `getaddrinfo`, `select/poll`.
- Netutils: `ifconfig`/`ip`, `ping`, `traceroute`, `netstat`, `nc`, `curl`-like client for Zenix-CC-hosted services, `sshd`-like remote shell (insecure toy crypto, flagged as such).

## 8. Graphics and windowing

### 8.1 Display backends
- **Console backend**: the text terminal via the CC `term` API.
- **Teletext framebuffer backend** (portable, works in the mod): each character cell holds 2x3 sub-pixels, using the teletext block characters with per-cell foreground and background colours chosen from the 16 palette entries. The palette can be reprogrammed, so a frame can have 16 colours at a time (palette management is a driver concern).
- **CraftOS-PC pixel backend** (dev only): true pixel graphics mode of the emulator for faster development. Never required for correctness.
- Monitors are separate display devices (`/dev/fb1`, ...). Sized-up monitors give far larger framebuffers than the computer's own screen.

### 8.2 Input
- Keyboard and mouse events from the computer terminal, and touch events from monitors, are normalized into `/dev/input/*` event streams. Monitors give click events only, so hover and drag are available on the computer terminal but not on monitors; the window system must degrade gracefully.

### 8.3 Windowing system (`zenixwin`)
- A **compositor** process owns the display devices and the input devices. Clients connect over a Unix-domain socket and exchange messages in a Wayland-like protocol: create surface, attach buffer, commit, damage, input events, focus, configure/resize.
- Client buffers are text-cell buffers or sub-pixel buffers. The compositor does clipping, damage tracking, and flush to the framebuffer.
- A client library (`libzenixwin`) for Lua, and for C programs (VM processes), plus a small toolkit.

### 8.4 Tiling window manager (`zenixwm`)
- An i3-style container tree: split horizontal/vertical, tabbed and stacked layouts, workspaces, floating windows, focus movement, resize, fullscreen, per-monitor workspaces.
- Keybindings and config in `/etc/zenixwm/config` and per-user config.
- Status bar, launcher, and notification surfaces as separate clients.

## 9. Security and isolation model

- The kernel enforces uid/gid permission checks in the VFS and signal permission checks.
- **VM processes are isolated**: they can only act through syscalls.
- **Native Lua processes are trusted code.** They run in a restricted environment, but Lua sandboxes on this platform are best-effort, so a hostile native program may escape. Therefore only trusted system software ships as native processes, and untrusted software should be compiled to the VM.
- Root-equivalent capabilities (raw sockets, `/dev` access, mount) need uid 0 as in Unix.
- Network authentication in WiFi/remote-shell is for modelling, not real confidentiality.

## 10. Boot sequence (summary)
1. CC boots its BIOS and runs the computer's `startup.lua`.
2. The bootstrap verifies the platform (CC:Tweaked version, quota, advanced computer, modem presence) and prints actionable errors.
3. The kernel loads core modules in order: logging, memory/vnode, VFS, devices, process/scheduler, syscalls, terminal, net.
4. The root filesystem is mounted, `/proc` and `/dev` are populated, `init` (PID 1) starts and runs `/etc/rc`.

## 11. Testing strategy
- **Unit tests in Lua** for the kernel modules, run in CraftOS-PC headless (check `craftos --help` for the current flags to run a script without a window).
- **Conformance matrix** per interface, with a test for each `done` entry.
- **Integration tests**: multi-computer networking tests (CraftOS-PC can run several computers, and the loopback network can be simulated by a test harness that routes `modem` messages between virtual computers).
- **Real-game validation**: before each milestone is closed, the milestone's acceptance script is run once on a real Minecraft 1.21.1 server with CC:Tweaked, because the emulator does not reproduce every limit (yield timeout, quotas, channel limits, monitor behaviour).
- **Performance benchmarks** tracked in the repo (instructions per second for the VM, packets per second, frames per second).

## 12. Mods and server config worth considering (all optional)
- **Server config for CC:Tweaked**: raise the computer storage quota, allow larger monitors where useful, adjust the wireless modem range.
- **A custom companion mod (only if the performance gate fails)**: a peripheral providing a native RISC-V emulator and larger/faster storage. This makes the project depend on a mod we maintain, so it is decision-gated.
- **Cross-dimension wireless** (ender modem equivalents) comes with CC:Tweaked and can be modelled as a different WiFi medium.
- Any additional third-party mod must be 1.21.1 compatible and recorded in `docs/dependencies` before use.

## 13. Open decisions (to settle early)
1. RV32 vs a custom bytecode for the VM (default: RV32IM, so existing toolchains work).
2. Contribution policy (OS name settled as **Zenix-CC** and license as **GPL-3.0-or-later** in M0-01).
3. Cooperative-only kernel for native processes (default) vs additional compile-time instrumentation to insert yield points.
4. `hostfs` first or `cfs` first (default: `hostfs`).
5. How strict the POSIX deviation list is allowed to be for native Lua processes (`fork`).
