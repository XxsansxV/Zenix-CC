-- tests/unit/proc/init_proc_test.lua - unit tests for PID 1 init (M1-09).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local syscall = require("kernel.syscall")
local console = require("kernel.dev.console")
local init_proc = require("kernel.proc.init_proc")

local T = {}

local function with_kernel(fn)
    local m = mock.new({ epoch_ms = 10000 })
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init()
    proc.init()
    syscall.init()
    console.init({ echo = false })
    local ok, err = pcall(fn, m)
    console.shutdown()
    syscall.shutdown()
    proc.shutdown()
    sched.shutdown()
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_kernel(function()
        local ok, err = init_proc.selftest()
        assert(ok, tostring(err))
    end)
end

function T.init_spawns_hello_sleeps_and_reaps()
    with_kernel(function(m)
        local t0 = m.epoch_ms()
        local p1 = assert(init_proc.start())
        assert(p1.pid == 1)

        sched.run(50)

        assert(p1.state == proc.STATE.ZOMBIE)
        assert(proc.wexitstatus(p1.exit_status) == 0,
            "init exited with " .. tostring(proc.wexitstatus(p1.exit_status)))
        assert(proc.count() == 1, "only init should remain after reaping hello")
        assert(m.epoch_ms() - t0 >= 200, "hello must have slept >= 200ms")

        local out = m.mock.console_text()
        assert(out:find("hello from Zenix-CC (pid=2, ppid=1)", 1, true), "greeting missing")
        assert(out:find("init: reaped pid 2 (status=0)", 1, true), "reap message missing")
    end)
end

function T.init_reaps_reparented_orphan_grandchild()
    with_kernel(function(m)
        local orphan_src = [[
            posix.nanosleep(0, 150000000) -- outlives parent
            assert(posix.getppid() == 1, "orphan must be reparented to PID 1")
            posix._exit(9)
        ]]
        local h = assert(m.fs.open("/bin/orphan.lua", "w"))
        h.write(orphan_src)
        h.close()

        local parent_src = [[
            local gpid = assert(posix.spawn("/bin/orphan.lua"))
            -- Exit immediately without waiting for grandchild -> orphans it to PID 1.
            posix._exit(3)
        ]]
        local p1 = assert(init_proc.start({
            target = { source = parent_src, name = "parent" },
        }))

        sched.run(80)

        assert(p1.state == proc.STATE.ZOMBIE and proc.wexitstatus(p1.exit_status) == 0)
        assert(proc.count() == 1, "both parent and reparented orphan must be reaped")

        local out = m.mock.console_text()
        assert(out:find("init: reaped pid 2 (status=3)", 1, true), "parent reap missing")
        assert(out:find("init: reaped pid 3 (status=9)", 1, true), "orphan reap missing")
        assert(out:find("init: reaped 2 child(ren); halting", 1, true), "total count mismatch")
    end)
end

return T
