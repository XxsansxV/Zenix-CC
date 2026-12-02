# Zenix-CC Roadmap

Task IDs are `M<milestone>-<nn>`. Use them in branch names, commits, and issues (see `AGENTS.md`).
A task is `[x]` only when its definition of done is met. Milestones are mostly sequential, but the marked **parallel** items can start earlier along the seams listed in `AGENTS.md` section 6.4.

Legend: **(H)** needs a human decision or a real-game check, **(P)** can run in parallel with other tasks in the same milestone.

---

## M0 - Foundations and spikes
Goal: a repo that boots a "hello" kernel, with the tools to test it, and answers to the biggest risks.

- [x] M0-01 Create repo skeleton from `ARCHITECTURE.md` section 2, license file, `.gitignore`. **(H: choose name and license)**
- [x] M0-02 `docs/setup.md`: installing CraftOS-PC, running a project folder as a computer, running headless tests, configuring a 1.21.1 test server/world with CC:Tweaked and raised storage quota.
- [x] M0-03 `tools/run-tests` runner (headless CraftOS-PC) with exit codes; one dummy passing test.
- [x] M0-04 Platform shim skeleton `kernel/platform/` and `mock.lua` (virtual time, virtual fs, virtual modems).
- [x] M0-05 `docs/ccapi-notes.md`: verified facts about yield limits, `fs` attributes and quota, modem channel limits, monitor sizes, teletext characters, event queue behaviour. Each fact has the experiment that proved it, in the emulator **and** in the real mod. **(H)**
- [x] M0-06 **Spike: RV32 interpreter speed.** Minimal RV32I loop in Lua, benchmark instructions/second in CraftOS-PC and in the real mod. Write `docs/decisions/0001-vm-performance.md` with real numbers. **(H: go/no-go for M5)**
- [x] M0-07 **Spike: teletext framebuffer.** Draw a gradient and a moving rectangle with the 2x3 sub-pixel scheme on the computer terminal and on a monitor; measure frame rate. **(P)**
- [ ] M0-08 **Spike: modem throughput.** Measure message size limits, latency, and loss on wired and wireless modems. **(P, H)**
- [x] M0-09 CI: run `tools/run-tests` on every PR (if a CI host can run CraftOS-PC headless; otherwise document local pre-merge checks).
- [x] M0-10 `docs/questions.md` and `docs/decisions/` templates.

**Exit:** `startup.lua` boots, prints a kernel banner, runs the test suite, and the three spike reports exist.

---

## M1 - Kernel core
Goal: processes, scheduling, syscalls (native process type), terminal output.

- [ ] M1-01 `core/errno`, `core/log` (ring buffer), `core/util`, `core/bitops`.
- [ ] M1-02 Boot sequence and platform checks with actionable error messages.
- [ ] M1-03 Event dispatcher: platform events routed to registered handlers.
- [ ] M1-04 Scheduler main loop with time budget per iteration; timers; wait queues.
- [ ] M1-05 Process table, PID allocation, credentials, process states.
- [ ] M1-06 Native process loader: sandboxed environment exposing only `posix`; coroutine-based syscalls.
- [ ] M1-07 Syscall dispatcher with argument validation; `getpid`, `getppid`, `_exit`, `spawn`/`posix_spawn`, `waitpid`, `nanosleep`, `clock_gettime`.
- [ ] M1-08 Console driver and a minimal line-based console (no termios yet).
- [ ] M1-09 `init` (PID 1) with orphan reparenting and zombie reaping.
- [ ] M1-10 Panic handler with screen dump; `/dev/kmsg` source.
- [ ] M1-11 Kernel selftests for all of the above. **(P)**

**Exit:** `init` spawns a native "hello" program that sleeps and exits; the parent reaps it; tests pass in CraftOS-PC and in the real game.

---

## M2 - VFS and filesystems
Goal: POSIX path and file semantics with persistence.

- [ ] M2-01 `vnode` interface, mount table, root mount.
- [ ] M2-02 File table and per-process fd table; `open`, `close`, `read`, `write`, `lseek`, `dup`, `dup2`, `fcntl` (core flags).
- [ ] M2-03 `tmpfs`.
- [ ] M2-04 `hostfs` with metadata sidecar (`docs/hostfs-format.md`). **(H: review format)**
- [ ] M2-05 Path resolution: `..`, symlinks with a hop limit (`ELOOP`), `ENAMETOOLONG`, mount crossing, trailing slash rules.
- [ ] M2-06 `mkdir`, `rmdir`, `unlink`, `rename`, `link`, `symlink`, `readlink`, `stat/lstat/fstat`, `readdir`/`opendir`.
- [ ] M2-07 Permissions: `chmod`, `chown`, `umask`, `access`, uid/gid checks, sticky bit, setuid on exec (design only, enforced in M5).
- [ ] M2-08 `devfs` (`/dev/null`, `/dev/zero`, `/dev/random`, `/dev/kmsg`) and `procfs` (basic: `/proc/self`, `/proc/<pid>/{status,cmdline,fd}`).
- [ ] M2-09 `rom` mount for read-only system files; the root filesystem layout (`/bin`, `/etc`, `/dev`, `/proc`, `/tmp`, `/home`, `/var`, `/usr`).
- [ ] M2-10 Users and groups: `/etc/passwd`, `/etc/group`, `getpwnam`, `getgrnam`.
- [ ] M2-11 Conformance tests for each interface above with POSIX references. **(P)**
- [ ] M2-12 `cfs` design note (inode/block layout in an image file) and a prototype. **(H)**
- [ ] M2-13 `cfs` implementation with hard links, atomic `rename`, `statfs`, `fsck`.
- [ ] M2-14 Disk-drive mounting (`mount`, `umount`) through the platform shim.

**Exit:** the OS boots from a persistent root filesystem, files survive reboot, and the conformance matrix lists file interfaces with tests.

---

## M3 - Terminal, pipes, signals, job control
Goal: an interactive POSIX environment for native programs.

- [ ] M3-01 termios data structures, `tcgetattr`, `tcsetattr`.
- [ ] M3-02 Line discipline: canonical mode, echo, erase/kill, `VMIN`/`VTIME`, control characters.
- [ ] M3-03 Console as a terminal device with keyboard input and ANSI-style output (a documented subset of escape sequences).
- [ ] M3-04 ptys (`posix_openpt`, `grantpt`, `unlockpt`, `ptsname`) and `/dev/pts`.
- [ ] M3-05 Sessions, process groups, controlling terminals, foreground/background.
- [ ] M3-06 Signals: masks, `sigaction`, `kill`, `raise`, `sigprocmask`, `sigsuspend`, default actions, `SIGCHLD`.
- [ ] M3-07 Pipes and FIFOs with correct blocking, `EPIPE`/`SIGPIPE`, and atomic writes up to `PIPE_BUF`.
- [ ] M3-08 `select`, `poll`.
- [ ] M3-09 Job control: `SIGTSTP`, `SIGSTOP`, `SIGCONT`, `waitpid` with `WUNTRACED`/`WCONTINUED`.
- [ ] M3-10 Virtual consoles (multiple ttys), login (`getty`/`login`).
- [ ] M3-11 Unix-domain sockets (stream and datagram), `socketpair`.
- [ ] M3-12 Conformance tests for the above. **(P)**

**Exit:** a native program can run in a pty, be stopped and resumed, be piped to another, and receive signals correctly.

---

## M4 - Native userland and shell
Goal: a usable system without the VM.

- [ ] M4-01 `posix.lua` completeness review against T1: list every POSIX.1 function not yet exposed in `CONFORMANCE.md`.
- [ ] M4-02 POSIX `sh` (native Lua implementation): grammar, quoting, expansions, redirections, pipelines, lists, functions, here-documents, `case`/`for`/`while`/`if`, special built-ins.
- [ ] M4-03 Shell job control, `PS1`/`PS2`, command history (as an interactive extension).
- [ ] M4-04 Core utilities, in batches (each a task): `echo cat ls cp mv rm mkdir rmdir ln chmod chown touch pwd`.
- [ ] M4-05 Text utilities: `head tail wc sort uniq cut tr tee grep sed`.
- [ ] M4-06 `find`, `xargs`, `test`/`[`, `expr`, `date`, `sleep`, `env`, `kill`, `ps`, `id`, `who`, `su`, `sudo`-like tool.
- [ ] M4-07 `awk` (POSIX), `ed` or `vi` (POSIX `vi` is a conformance target).
- [ ] M4-08 `man`-style help system and `/usr/share` docs.
- [ ] M4-09 System init scripts, `shutdown`/`reboot`, `syslog`-like logging.
- [ ] M4-10 Utility conformance tests. **(P)**

**Exit:** boot, log in, edit a file, run a script with pipes and redirections, manage jobs.

---

## M5 - VM and the C ABI (gated by the M0-06 decision)
Goal: compiled C programs run, with `fork`.

- [ ] M5-01 **(H)** Decision note: proceed with Lua VM, optimize first, or use a companion mod peripheral. Based on M0-06 numbers.
- [ ] M5-02 RV32IM interpreter: decode, execute, traps, memory (paged), time-slice budget.
- [ ] M5-03 ELF loader for static RV32 executables; `exec` for VM processes.
- [ ] M5-04 Syscall bridge (`ecall`), ABI documented in `docs/vm-abi.md`.
- [ ] M5-05 `fork` for VM processes (memory copy first, copy-on-write after).
- [ ] M5-06 Optimization: block caching/translation to Lua closures; re-benchmark. **(P)**
- [ ] M5-07 Cross toolchain on the host (`tools/toolchain/`): compiler, linker, build scripts; reproducible build instructions.
- [ ] M5-08 libc port (musl-based) with Zenix-CC syscall layer; headers; startup code.
- [ ] M5-09 Run the Open POSIX Test Suite subset for process/file/signal interfaces; track pass rate in `CONFORMANCE.md`. **(P)**
- [ ] M5-10 Rebuild selected utilities in C to validate the toolchain (`busybox`-like or hand-picked).
- [ ] M5-11 `setuid`/`setgid` exec semantics and permissions for VM programs.
- [ ] M5-12 Dynamic memory and shared memory (`mmap` subset, `shm_open`).

**Exit:** a C hello world, a C program that forks and pipes, and a C-built utility run on Zenix-CC; benchmark numbers recorded.

---

## M6 - Networking: link, IP, UDP, TCP
Goal: full IP stack between computers over wired and wireless modems.

- [ ] M6-01 `docs/net-wire-format.md`: frame layout, MAC assignment, channel usage, MTU. **(H)**
- [ ] M6-02 Interface abstraction, loopback interface, routing table.
- [ ] M6-03 Ethernet-over-modem driver (wired and wireless as a plain medium), with a simulated multi-node test network. **(P)**
- [ ] M6-04 ARP with cache and timeouts.
- [ ] M6-05 IPv4: header handling, checksums, fragmentation and reassembly, TTL.
- [ ] M6-06 ICMP: echo, destination unreachable, time exceeded; `ping`, `traceroute`.
- [ ] M6-07 UDP and the socket layer (`socket`, `bind`, `sendto`, `recvfrom`); fd integration with `poll`.
- [ ] M6-08 TCP: state machine, three-way handshake, teardown, sequence numbers, retransmission, windows.
- [ ] M6-09 TCP: congestion control, delayed ACKs, keep-alive, `SO_*`/`TCP_*` options, backlog.
- [ ] M6-10 BSD socket API completeness: `listen`, `accept`, `connect`, `shutdown`, `getsockopt/setsockopt`, `getsockname/getpeername`, `select/poll`.
- [ ] M6-11 DHCP client and server, DNS stub resolver, `getaddrinfo`, `/etc/hosts`, `/etc/resolv.conf`.
- [ ] M6-12 Netutils: `ifconfig`/`ip`, `netstat`, `nc`, a simple HTTP server and client, `telnetd`-style remote login.
- [ ] M6-13 Packet-loss and reordering tests; TCP behaviour under adverse conditions. **(P)**
- [ ] M6-14 Real-game validation: a three-computer network (client, router, server) with a TCP transfer. **(H)**
- [ ] M6-15 IPv6 (optional stretch).

**Exit:** two computers exchange files over TCP across a router computer in the real game.

---

## M7 - WiFi
Goal: infrastructure-mode WiFi over wireless modems.

- [ ] M7-01 `docs/wifi-protocol.md`: management frames (beacon, probe, auth, assoc, deauth) and data frames.
- [ ] M7-02 Station mode: scan, join (open), rejoin, signal estimation from distance.
- [ ] M7-03 AP mode: beacons, station table, forwarding between stations and the wired side (bridge).
- [ ] M7-04 PSK authentication mode (hash-based, documented as non-secure).
- [ ] M7-05 `iw`/`wpa`-style tools: `wifi scan`, `wifi connect`, `wifi ap`.
- [ ] M7-06 Roaming between access points; DHCP on connect.
- [ ] M7-07 Range and interference tests in the real game. **(H)**

**Exit:** a station joins an AP by SSID, gets an address, and reaches a wired host.

---

## M8 - Graphics
Goal: framebuffer and input devices.

- [ ] M8-01 `/dev/fb*` interface and `ioctl`s (geometry, palette, flush).
- [ ] M8-02 Teletext backend: 2x3 sub-pixel mapping, colour quantization into the 16-colour palette, dirty-region flushing.
- [ ] M8-03 Monitor discovery and multi-output support (`fb1`, ...).
- [ ] M8-04 CraftOS-PC pixel backend (dev only). **(P)**
- [ ] M8-05 `/dev/input/*`: keyboard, mouse (computer terminal), touch (monitors); capability flags.
- [ ] M8-06 Graphics library (`libfb`): lines, rects, blits, text, fonts.
- [ ] M8-07 Benchmarks: full-frame update cost and sustained frame rate. **(P)**
- [ ] M8-08 Demo programs: image viewer, simple game, palette test.

**Exit:** a graphics demo runs on the computer screen and on a monitor in the real game.

---

## M9 - Windowing system and tiling window manager
Goal: compositor, protocol, tiling WM.

- [ ] M9-01 `docs/zenixwl-protocol.md`: messages, object model, versioning. **(H)**
- [ ] M9-02 Compositor core: outputs, surfaces, damage tracking, composition into fb.
- [ ] M9-03 Server side of `zenixwl` on a Unix-domain socket; client lifecycle.
- [ ] M9-04 `libzenixwin` (Lua) and a text-cell terminal emulator client (runs a shell in a pty inside a window).
- [ ] M9-05 Input routing: focus, keyboard, pointer, touch fallback.
- [ ] M9-06 `zenixwm`: container tree, split layouts, focus movement, resize, workspaces.
- [ ] M9-07 `zenixwm`: tabbed/stacked layouts, floating windows, fullscreen, multi-monitor workspaces.
- [ ] M9-08 Config file, keybinding engine, IPC for status clients.
- [ ] M9-09 Status bar, launcher, notification client.
- [ ] M9-10 `libzenixwin` for C (VM processes) and a minimal toolkit.
- [ ] M9-11 Graphical apps: file manager, text editor, image viewer.
- [ ] M9-12 Real-game validation on a monitor wall. **(H)**

**Exit:** several windows tiled across the screen, each running a shell or app, driven by keyboard and mouse/touch.

---

## M10 - Conformance, hardening, release
- [ ] M10-01 Generate `CONFORMANCE.md` from test results; review every non-`done` entry.
- [ ] M10-02 Run the full Open POSIX Test Suite subset and the utility tests; triage failures.
- [ ] M10-03 Resource-limit and fuzz testing (syscall arguments, malformed packets, malformed ELF).
- [ ] M10-04 Performance pass (VM, TCP, compositor).
- [ ] M10-05 Installer: build a disk image/installer disk for a fresh computer.
- [ ] M10-06 User manual, developer manual, contribution guide.
- [ ] M10-07 Release process and versioning.

---

## Open questions to resolve early
- ~~OS name and license (M0-01).~~ Resolved: **Zenix-CC**, GNU GPL v3.0 (`GPL-3.0-or-later`).
- VM performance outcome and its effect on T2 scope (M0-06, M5-01).
- Whether `fork` for native Lua processes stays a documented deviation (see `DESIGN.md` section 13).
- Which mods/config changes the team is willing to require (`DESIGN.md` section 12).
