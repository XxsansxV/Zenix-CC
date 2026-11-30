# AGENTS.md - Instructions for AI agents and human contributors

This file is the entry point for every agent (Antigravity or otherwise) and every human working on Zenix-CC. Read it fully before changing anything.

## 1. Project in one paragraph
Zenix-CC is a POSIX-oriented Unix-like OS for the Minecraft mod CC:Tweaked (Minecraft 1.21.1), written in Lua, with TCP/IP, WiFi over wireless modems, a framebuffer, a windowing system, and a tiling window manager. We develop and test in CraftOS-PC and validate in a real Minecraft world.

## 2. Reading order
1. `DESIGN.md` - what we are building and why.
2. `ARCHITECTURE.md` - how the code is structured.
3. `ROADMAP.md` - the task list. Work only on tasks listed there.
4. The README/header comment of the module you are touching.

If these documents contradict each other or the code, **stop and flag it** in your PR description or in `docs/questions.md`; do not silently pick one.

## 3. Ground rules

### 3.1 Do not invent facts
- **Never guess CC:Tweaked or CraftOS-PC API behaviour.** If you are not certain, check the official CC:Tweaked documentation or write a small test in the emulator and record the result in `docs/ccapi-notes.md`. Behaviour described from memory is a bug waiting to happen.
- **Never guess POSIX behaviour.** Cite the spec section (for example `POSIX.1-2024, open(), "Errors"`) in a comment or in the test for any non-obvious behaviour. When POSIX and Linux differ, follow POSIX unless an exception is recorded in `DESIGN.md`.
- If you do not know, write the question down and move on to something else. Do not fill gaps with plausible code.

### 3.2 Platform constraints (always in force)
- Target language level is what CC:Tweaked's Lua supports. Do not use syntax or libraries that are not available there. The `debug` library is not available to our code.
- **Every loop must yield or be bounded.** A computer that runs too long without yielding is killed. Long work must be chunked with explicit budgets.
- Only `kernel/platform/` may call CC global APIs (`fs`, `term`, `peripheral`, `os.pullEvent`, ...). Everything else uses the shim.
- No busy-waiting. Block on wait queues or timers.
- Be careful with memory and file size; the storage quota is small. Do not commit large generated files.
- No dependencies on third-party mods unless listed in `docs/dependencies`.

### 3.3 Architecture rules
- Kernel code never throws into user space. Return `nil, errno`.
- All user-supplied arguments are validated in `kernel/syscall/`.
- Filesystems implement the vnode interface only; POSIX semantics belong in the VFS.
- New cross-module interfaces need a short design note in `docs/decisions/NNNN-title.md` before the implementation PR.
- Prefer small modules with `init()`, optional `shutdown()`, and `selftest()`.

## 4. Code style
- Lua, 4-space indentation, no tabs, line length 100.
- `local` everything; no new globals. Module pattern: `local M = {}` ... `return M`.
- Names: `snake_case` for functions and variables, `UPPER_CASE` for constants, `PascalCase` only for classes/object types.
- Public functions have a comment header: purpose, parameters, return values, errno values, spec reference.
- Error constants come from `kernel/core/errno.lua`; do not use raw integers.
- Run the formatter/linter configured in `tools/` before committing (once added; until then, keep to this guide).

## 5. Testing
- Every PR with behaviour changes adds or updates tests in `tests/`.
- Unit tests: `tests/unit/<module>/`. Conformance tests: `tests/conformance/<interface>.lua`. Integration tests: `tests/integration/`.
- Run all tests headless in CraftOS-PC with the project runner in `tools/` (flags for headless mode depend on your CraftOS-PC version; check `craftos --help` and document the working command in `docs/setup.md`).
- Tests must be deterministic. Use the mock platform's virtual time and virtual network rather than real time.
- A PR is not done if tests fail, or if a conformance entry is marked `done` without a test.
- Milestone-closing PRs include the steps to reproduce the acceptance run in a **real Minecraft 1.21.1 + CC:Tweaked world**, and the result (pass/fail with notes). The emulator does not reproduce every limit.

## 6. Git workflow

### 6.1 Branches and PRs
- `main` is always bootable and passes tests. **No direct pushes to `main`, no force-pushes to shared branches.**
- One task ID per branch: `m3-07-pipe-semantics`, `fix/m6-08-tcp-retransmit`.
- Keep PRs small (aim for under about 400 changed lines excluding tests and generated files). Split larger work.
- Rebase on `main` before opening the PR; resolve conflicts, do not discard other people's changes.

### 6.2 Commit messages
`<area>: <short imperative summary>` then an optional body, and a trailer with the task ID. Example:
```
vfs: return ELOOP after 40 symlink hops

POSIX.1-2024, "Pathname Resolution".

Task: M2-05
```

### 6.3 Claiming work
- Before starting a task, open an issue (or comment on it) named with the task ID and claim it. One owner per task.
- Do not edit another person's in-progress files without coordinating.
- `ROADMAP.md` checkboxes are updated only in the PR that completes the task, and only by that PR's author, to avoid merge conflicts. Mark the task `[x]` in the same PR.

### 6.4 Directory ownership (to reduce conflicts)
Parallel work is encouraged along these seams: `kernel/vfs` + `kernel/fs`, `kernel/proc` + `kernel/sched` + `kernel/signal`, `kernel/net`, `kernel/vm`, `kernel/dev` (console, fb, input), `userland/`, `lib/`. Cross-seam changes need a note in the PR description naming the other area's owner.

## 7. Definition of done
A task is done only when:
1. The behaviour matches `DESIGN.md` and the cited spec text.
2. Tests exist and pass in CraftOS-PC headless.
3. No new global variables, no unbounded loops, no direct CC API calls outside the shim.
4. Documentation is updated (module header, `docs/`, `CONFORMANCE.md` entry if applicable).
5. The roadmap checkbox is ticked and the PR description says what was and was not verified.

## 8. What agents must not do
- Do not make changes outside the task's scope ("while I was here" refactors go in a separate PR).
- Do not delete or weaken tests to make them pass.
- Do not mark an interface `done` in the conformance matrix without a test.
- Do not add features, mods, or dependencies that are not in the design without an approved decision note.
- Do not commit secrets, world saves, or large binaries.
- Do not fabricate benchmark numbers, test results, or API behaviour. Report what you actually ran.

## 9. When you are blocked or unsure
1. Re-read the relevant design section.
2. Write a minimal experiment in CraftOS-PC and record the result.
3. If still unclear, add an entry to `docs/questions.md` (task ID, the question, what you tried, the options you see) and continue with another task. A human will answer.

## 10. Task prompt template (for humans starting an agent)
```
Task: <ID from ROADMAP.md>
Read AGENTS.md, DESIGN.md (sections: ...), ARCHITECTURE.md (sections: ...).
Scope: <exactly what to change>
Out of scope: <what not to touch>
Acceptance: <tests/commands that must pass>
If anything is ambiguous, add it to docs/questions.md and do not guess.
```
