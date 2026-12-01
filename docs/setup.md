# Zenix-CC Development and Test Environment Setup

This guide covers installing CraftOS-PC, running the Zenix-CC repository as a virtual computer, executing headless tests, and configuring a Minecraft 1.21.1 + CC:Tweaked world/server for real-game validation.

> **Verification baseline:** All CraftOS-PC commands in this guide were verified locally on **CraftOS-PC v2.8.3** (emulating `ComputerCraft 1.112.0`). CLI flags can vary across CraftOS-PC versions; run `craftos --help` to confirm the flags supported by your installation.

---

## 1. Prerequisites

- **Git**
- **CraftOS-PC** (for local development and headless automated tests)
- **Minecraft 1.21.1 + CC:Tweaked** (required for milestone acceptance runs and in-game API verification; see `AGENTS.md` section 5)

---

## 2. Installing CraftOS-PC

Download official installers and packages from [craftos-pc.cc](https://www.craftos-pc.cc/).

### Linux

- **Ubuntu / Linux Mint (PPA):**
  ```bash
  sudo add-apt-repository ppa:jackmacwindows/ppa
  sudo apt update
  sudo apt install craftos-pc
  ```
- **Fedora (COPR):**
  ```bash
  sudo dnf copr enable lemoonstar/CraftOS-PC
  sudo dnf install craftos-pc
  ```
- **Arch Linux (AUR):**
  ```bash
  yay -S craftos-pc-bin
  ```
- **Other Linux distributions:** Download `CraftOS-PC.x86_64.AppImage` from [craftos-pc.cc](https://www.craftos-pc.cc/), mark it executable (`chmod +x`), and run it directly.

### macOS

- **Homebrew:**
  ```bash
  brew tap MCJack123/CraftOSPC
  brew install --cask craftos-pc
  ```
- **Manual:** Download the `.dmg` from [craftos-pc.cc](https://www.craftos-pc.cc/) and drag `CraftOS-PC.app` into `/Applications`.

### Windows

- Download and run `CraftOS-PC-Setup.exe` from [craftos-pc.cc](https://www.craftos-pc.cc/).
- If you plan to run headless tests from a terminal, ensure the console executable option is installed and on your `PATH`.

### Verify installation

```bash
craftos --version
craftos --help
```

---

## 3. Running the Project Folder as a Computer

Clone the repository and replace `/path/to/Zenix-CC` below with your checkout path (for example `$(pwd)` from the repository root).

### Option A: Read-only mount (recommended for keeping the working tree clean)

Mount the repository read-only at `/zenix` inside an isolated CraftOS-PC data directory:

```bash
craftos -d /tmp/zenix-cc-data --mount-ro zenix=/path/to/Zenix-CC
```

Inside the CraftOS shell, boot Zenix-CC:

```text
/zenix/startup.lua
```

- Any files created by programs on `/` stay inside `/tmp/zenix-cc-data/computer/0/`, leaving your git working tree untouched.
- Use `--cli` instead of the default GUI renderer if you want an interactive terminal (ncurses) session without opening a window:
  ```bash
  craftos --cli -d /tmp/zenix-cc-data --mount-ro zenix=/path/to/Zenix-CC
  ```

### Option B: Direct root via `--start-dir` (boots `startup.lua` automatically)

To mount the repository directly as `/` on computer `0` so CraftOS executes `/startup.lua` on boot:

```bash
craftos -d /tmp/zenix-cc-data --start-dir /path/to/Zenix-CC
```

> **Caution:** `--start-dir` mounts the target directory **read-write** as `/`. Any files written to `/` by code inside CraftOS-PC will be written directly into your git working tree. Use `git status` after interactive sessions, or point `--start-dir` at a temporary copy when testing write-heavy filesystem code.

### Important `require()` path detail

In CC:Tweaked / CraftOS-PC, `require()` resolves module paths relative to the **running script's directory**, not `shell.dir()`.

- `/zenix/startup.lua` resolves `require("kernel.boot")` to `/zenix/kernel/boot.lua`.
- Code executed from `/` (such as `--exec` at startup) must use `require("zenix.kernel.boot")` when the repository is mounted at `/zenix`.

---

## 4. Running Headless Tests in CraftOS-PC

CraftOS-PC supports non-interactive execution with `--headless` (writes terminal output to stdout without opening a GUI window).

### Verified headless smoke test command (CraftOS-PC v2.8.3)

```bash
craftos --headless -d /tmp/zenix-cc-test-data \
  --mount-ro zenix=/path/to/Zenix-CC \
  --exec "local ok1 = shell.run('/zenix/startup.lua'); local b = require('zenix.kernel.boot'); local ok2, err = b.selftest(); print('BOOT:', ok1, 'SELFTEST:', ok2, err); os.shutdown()"
```

Expected output includes:

```text
Zenix-CC 0.0.1-dev booting...
BOOT:	true	SELFTEST:	true	nil
```

Exit code is `0` when `os.shutdown()` completes cleanly.

### Using `--script` for multi-line test drivers

For larger test entry points, pass a host-side Lua script file with `--script`:

```bash
craftos --headless -d /tmp/zenix-cc-test-data \
  --mount-ro zenix=/path/to/Zenix-CC \
  --script /path/to/driver.lua
```

### Verified CraftOS-PC headless quirks

- **`--exec` and `--script` run before normal startup scripts.** If your `--exec` snippet or `--script` calls `os.shutdown()`, `/startup.lua` will not run automatically unless you explicitly invoke it (e.g., `shell.run("/zenix/startup.lua")`).
- **Terminal redraw output:** `--headless` prints incremental terminal redraws separated by `\r` (carriage returns) and padded spaces.
- **Project test runner:** use `tools/run-tests` (see below); it wraps this headless invocation and returns exit codes for CI and local pre-merge checks.

### Project test runner: `tools/run-tests`

```bash
tools/run-tests                    # unit suite
tools/run-tests unit selftest      # only tests whose "file::name" contains "selftest"
tools/run-tests conformance        # or: integration
CRAFTOS=/path/to/craftos tools/run-tests
```

- Exit codes: `0` all passed, `1` a test failed, `2` harness error (CraftOS-PC missing, bad suite, no result produced).
- The repository is mounted read-only at `/zenix` in a throwaway data directory; the working tree is never modified.
- Test files are `tests/<suite>/**/*_test.lua`. Each returns a table of `name = function`; a test fails if it raises an error. Modules are loaded with `require("kernel.boot")` style paths (the driver sets `package.path` for `/zenix`).
- The driver (`tools/test-driver.lua`) writes its report to a result file instead of stdout, because headless stdout contains terminal redraw noise.

### Continuous integration (GitHub Actions)

`.github/workflows/tests.yml` runs `tools/run-tests unit` on every pull request and on pushes to
`main`, on `ubuntu-24.04`. It installs CraftOS-PC from the PPA, falling back to the AppImage
(wrapped as `craftos`) if the PPA install fails. Add the `conformance` and `integration` suites to
the workflow when they contain tests.

- Recommended repository setting (needs a maintainer): protect `main` and require the
  `unit tests (CraftOS-PC headless)` check before merging (`AGENTS.md` 6.1).
- Run the same check locally before opening a PR: `tools/run-tests`.
- The CI result only covers CraftOS-PC; milestone-closing PRs still need the real-game run
  (section 6).

### CraftOS-PC vs real CC:Tweaked differences to keep in mind

CraftOS-PC creates `<data-dir>/config/global.json` on first run. Several defaults differ from real CC:Tweaked in Minecraft:

- `abortTimeout` defaults to `17000` (17 s) in CraftOS-PC v2.8.3, which is more permissive than real CC:Tweaked's yield timeout.
- `vanilla` defaults to `false`, exposing CraftOS-PC-only APIs (`periphemu`, `mounter`, `config`). Kernel and userland code must never depend on these outside dev-only backends or `kernel/platform/`.
- In CraftOS-PC v2.8.3, `fs.getCapacity("/")` reports the host filesystem capacity rather than enforcing the default 1 MB CC:Tweaked quota.

Exact side-by-side measurements between CraftOS-PC and real CC:Tweaked will be recorded in `docs/ccapi-notes.md` (**M0-05**).

---

## 5. Configuring a Minecraft 1.21.1 + CC:Tweaked Test World or Server

Before closing any milestone, acceptance tests must be run in a real **Minecraft 1.21.1** world or server running **CC:Tweaked** (`AGENTS.md` section 5).

### 5.1 Install Minecraft 1.21.1 and CC:Tweaked

1. Create a Minecraft **1.21.1** instance (singleplayer or dedicated server) using a mod loader supported by CC:Tweaked for 1.21.1 (**NeoForge** or **Fabric**).
2. Download the matching **CC:Tweaked** build for Minecraft 1.21.1 from [Modrinth](https://modrinth.com/mod/cc-tweaked) (or CurseForge) and place the `.jar` in the `mods/` directory.
3. Launch the world or server once so CC:Tweaked generates its default configuration files, then stop/close the world.

### 5.2 Locate `computercraft-server.toml`

CC:Tweaked stores server-side limits in `computercraft-server.toml`:

- **Singleplayer world:**
  `<minecraft-instance>/saves/<world-name>/serverconfig/computercraft-server.toml`
- **Dedicated server:**
  `<server-root>/<world-name>/serverconfig/computercraft-server.toml`
  *(On some loaders/setups, check `<server-root>/config/computercraft-server.toml` if not present under `serverconfig/`. To apply defaults to newly created worlds on a server, place the file in `<server-root>/defaultconfigs/computercraft-server.toml`.)*

> **Note:** On multiplayer servers, `computercraft-server.toml` must be edited on the server; client-side edits do not affect server limits.

### 5.3 Raise the storage quota (required)

CC:Tweaked's default `computer_space_limit` is `1000000` bytes (~1 MB), which is too small for a full OS, userland utilities, and disk images (`DESIGN.md` sections 6 and 12).

Edit `computercraft-server.toml` and raise `computer_space_limit` (at least **16 MB** recommended for early milestones; **64 MB+** recommended once VM/C binaries and `cfs` images are added):

```toml
# The disk space limit for computers and turtles, in bytes.
computer_space_limit = 64000000

# The disk space limit for floppy disks, in bytes (default: 125000).
# Optional: raise if testing installer or data disks.
floppy_space_limit = 4000000
```

### 5.4 Optional settings for networking and graphics milestones

These defaults are sufficient for M0–M5, and can be tuned for M6–M9 testing:

```toml
[peripheral]
    # Wireless modem range in blocks (defaults: 64 low altitude, 384 high altitude).
    modem_range = 64
    modem_high_altitude_range = 384
    modem_range_during_storm = 64
    modem_high_altitude_range_during_storm = 384

[term_sizes.monitor]
    # Maximum monitor size in blocks (Range: 1 ~ 32; defaults: 8 x 6).
    width = 8
    height = 6
```

### 5.5 Apply configuration changes

- **Singleplayer:** Re-open the world.
- **Dedicated server:** Restart the server (or run `/reload` from the server console).

### 5.6 Deploy Zenix-CC to an in-game computer

1. In your test world (Creative mode recommended), place an **Advanced Computer**.
2. Right-click the computer to boot it once, then run `id` in the CraftOS shell to note its numeric computer ID (for example `0`).
3. On the host machine, locate that computer's save directory:
   - **Singleplayer:** `<minecraft-instance>/saves/<world-name>/computercraft/computer/<id>/`
   - **Dedicated server:** `<server-root>/<world-name>/computercraft/computer/<id>/`
4. Copy the Zenix-CC files (`startup.lua`, `kernel/`, `lib/`, `userland/`, `etc/`, `tests/`, excluding `.git/`) into that `<id>/` directory.
5. In-game, run `reboot` on the computer and verify it prints the boot banner (`Zenix-CC 0.0.1-dev booting...`).
6. Verify the raised storage quota inside CraftOS:
   ```text
   lua
   > fs.getCapacity("/")
   ```
   Confirm the returned value matches your configured `computer_space_limit`.

---

## 6. Milestone Real-Game Validation Checklist

When closing a milestone (`AGENTS.md` section 5), record the following in the PR description:

1. Minecraft version (`1.21.1`), mod loader and version (NeoForge/Fabric), and exact CC:Tweaked version.
2. Relevant `computercraft-server.toml` overrides (especially `computer_space_limit`).
3. Exact steps to reproduce the milestone acceptance run in-game.
4. Observed result (pass/fail) and any differences compared to CraftOS-PC (also record newly discovered API facts in `docs/ccapi-notes.md`).
