-- tests/integration/m1_exit_test.lua - Milestone M1 integration & exit tests (M1-11).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Verifies the Milestone M1 exit criteria (ROADMAP.md):
--   1. All M1 kernel module selftests pass.
--   2. Full boot -> PID 1 (init) spawns native "hello" program -> hello prints,
--      sleeps via nanosleep(), and exits -> init reaps it with zero zombies.

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local boot = require("kernel.boot")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local kmsg = require("kernel.dev.kmsg")
local init_proc = require("kernel.proc.init_proc")

local T = {}

function T.all_m1_kernel_selftests_pass()
    local m = mock.new({ capacity = 64 * 1024 * 1024 })
    platform.set(m)
    local ok, rep = boot.init({ quiet = true })
    assert(ok == true, "boot.init failed: " .. tostring(rep))

    local summary = boot.run_all_selftests()
    platform.reset()

    assert(summary.ok == true, "kernel selftests failed: " .. tostring(summary.failed))
    assert(summary.passed == #boot.CORE_MODULES,
        "expected " .. tostring(#boot.CORE_MODULES)
        .. " selftests, got " .. tostring(summary.passed))
end

function T.m1_exit_mock_boot_init_hello_reap()
    local m = mock.new({ epoch_ms = 50000, capacity = 64 * 1024 * 1024 })
    platform.set(m)

    local ok, rep = boot.init({ quiet = true })
    assert(ok == true and rep ~= nil)

    local t0 = m.epoch_ms()
    local p1 = assert(init_proc.start())
    sched.run(80)

    local dt = m.epoch_ms() - t0
    local out = m.mock.console_text()
    local kmsg_dump = kmsg.read_all()
    local p1_state = p1.state
    local p1_code = proc.wexitstatus(p1.exit_status)
    local remaining = proc.count()
    platform.reset()

    assert(p1_state == proc.STATE.ZOMBIE and p1_code == 0, "init did not exit cleanly")
    assert(remaining == 1, "expected only PID 1 remaining, got " .. tostring(remaining))
    assert(dt >= 200, "expected >= 200ms sleep, got " .. tostring(dt))
    assert(out:find("hello from Zenix-CC (pid=2, ppid=1)", 1, true), "hello output missing")
    assert(out:find("init: reaped pid 2 (status=0)", 1, true), "reap output missing")
    assert(kmsg_dump:find("boot: Zenix-CC", 1, true), "/dev/kmsg missing boot log")
end

function T.m1_exit_real_cc_hello_file_runs_and_reaps()
    -- Runs directly against the real CraftOS-PC platform backend using userland/apps/hello.lua.
    platform.reset()
    local plat = platform.get()
    local hello_path = "/zenix/userland/apps/hello.lua"
    if not plat.fs.exists(hello_path) then
        hello_path = "/userland/apps/hello.lua"
    end
    assert(plat.fs.exists(hello_path), "hello.lua not found on filesystem")

    local ok = boot.init({ quiet = true })
    assert(ok == true)

    local t0 = plat.epoch_ms()
    local p1 = assert(init_proc.start({
        target = hello_path,
        argv = { "50000000" }, -- 50ms real sleep in CraftOS-PC
        quiet = true,
    }))
    sched.run(200)
    local dt = plat.epoch_ms() - t0

    assert(p1.state == proc.STATE.ZOMBIE and proc.wexitstatus(p1.exit_status) == 0,
        "real CC init run failed")
    assert(proc.count() == 1, "child must be reaped")
    assert(dt >= 40, "real timer sleep too short: " .. tostring(dt) .. "ms")
end

return T
