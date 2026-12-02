-- tests/bench/run_m1_acceptance.lua - Milestone M1 real-game acceptance script.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Runs the full Milestone M1 acceptance check on CraftOS-PC or a real Minecraft
-- 1.21.1 + CC:Tweaked computer:
--   1. boot.init() + platform check report
--   2. boot.run_all_selftests() across all 14 M1 kernel modules
--   3. PID 1 (init) spawns userland/apps/hello.lua -> sleeps 200ms -> exits -> reaped
-- Saves results to /m1-acceptance-result.txt.
--
-- Usage in-game (from computer root):
--   tests/bench/run_m1_acceptance.lua

if fs and fs.isDir("/zenix") then
    package.path = "/zenix/?.lua;/zenix/?/init.lua;" .. package.path
else
    package.path = "/?.lua;/?/init.lua;" .. package.path
end

local platform = require("kernel.platform")
local boot = require("kernel.boot")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local init_proc = require("kernel.proc.init_proc")

local lines = {}
local function emit(s)
    lines[#lines + 1] = s
    print(s)
end

emit("# Zenix-CC Milestone M1 Acceptance Run")
emit("Host: " .. tostring(_HOST or "unknown") .. " | Lua: " .. tostring(_VERSION))
emit("")

local ok, rep = boot.init({ quiet = true })
emit("boot.init: ok=" .. tostring(ok)
    .. " modules=" .. tostring(rep and rep.loaded and #rep.loaded or 0)
    .. " warnings=" .. tostring(rep and rep.warnings and #rep.warnings or 0)
    .. " errors=" .. tostring(rep and rep.errors and #rep.errors or 0))
if rep and rep.warnings then
    for _, w in ipairs(rep.warnings) do
        emit("  WARN: " .. w)
    end
end

local summary = boot.run_all_selftests()
emit(string.format(
    "kernel_selftests: ok=%s passed=%d failed=%d",
    tostring(summary.ok), summary.passed, summary.failed
))
for _, r in ipairs(summary.results) do
    emit(string.format("  %s %s%s", r.ok and "PASS" or "FAIL", r.name,
        r.msg and (" (" .. tostring(r.msg) .. ")") or ""))
end

local plat = platform.get()
local hello_path = plat.fs.exists("/userland/apps/hello.lua")
    and "/userland/apps/hello.lua"
    or (plat.fs.exists("/zenix/userland/apps/hello.lua")
        and "/zenix/userland/apps/hello.lua" or nil)

local t0 = plat.epoch_ms()
local p1 = assert(init_proc.start({ target = hello_path }))
sched.run(200)
local dt = plat.epoch_ms() - t0

local exit_ok = (p1.state == proc.STATE.ZOMBIE
    and proc.wexitstatus(p1.exit_status) == 0
    and proc.count() == 1)
emit("")
emit(string.format(
    "m1_exit_hello_reap: ok=%s init_exit=%s remaining_procs=%d elapsed_ms=%d",
    tostring(exit_ok), tostring(p1.exit_status and proc.wexitstatus(p1.exit_status)),
    proc.count(), dt
))
emit("OVERALL: " .. ((ok and summary.ok and exit_ok) and "PASS" or "FAIL"))

if fs and fs.open then
    local h = fs.open("/m1-acceptance-result.txt", "w")
    if h then
        h.write(table.concat(lines, "\n") .. "\n")
        h.close()
        print("Saved report to /m1-acceptance-result.txt")
    end
end

if fs and fs.isDir("/zenix") and os and os.shutdown then
    os.shutdown()
end
