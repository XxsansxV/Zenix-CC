-- tests/unit/core/panic_kmsg_test.lua - unit tests for panic & /dev/kmsg (M1-10).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local panic = require("kernel.core.panic")
local kmsg = require("kernel.dev.kmsg")

local T = {}

local function with_kernel(fn)
    local m = mock.new({ epoch_ms = 2000 })
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init()
    proc.init()
    panic.init()
    kmsg.init()
    local ok, err = pcall(fn, m)
    proc.shutdown()
    sched.shutdown()
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftests_pass()
    with_kernel(function()
        local ok1, err1 = panic.selftest()
        assert(ok1, tostring(err1))
        local ok2, err2 = kmsg.selftest()
        assert(ok2, tostring(err2))
    end)
end

function T.panic_dumps_screen_logs_emerg_and_stops_scheduler()
    with_kernel(function(m)
        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        log.info("boot", "kernel ready")

        assert(not panic.has_panicked())
        assert(panic.assert(true, "should not panic") == true)
        assert(not panic.has_panicked())

        local ok = panic.assert(false, "invariant broken", { detail = "test_detail" })
        assert(ok == false)
        assert(panic.has_panicked())

        local rep = panic.last()
        assert(rep and rep.reason == "invariant broken" and rep.detail == "test_detail")

        local screen = m.mock.console_text()
        assert(screen:find("=== ZENIX-CC KERNEL PANIC ===", 1, true), "header missing")
        assert(screen:find("Reason: invariant broken", 1, true), "reason missing")
        assert(screen:find("Detail: test_detail", 1, true), "detail missing")
        assert(screen:find("pid=1 ppid=0", 1, true), "proc snapshot missing")
        assert(screen:find("kernel ready", 1, true), "log tail missing")
        assert(screen:find("System halted.", 1, true), "footer missing")
        assert(p1 ~= nil)
    end)
end

function T.kmsg_streams_records_and_handles_partial_reads_and_writes()
    with_kernel(function(m)
        log.info("boot", "first")
        m.mock.advance(50)
        log.warn("vfs", "second")

        local h = kmsg.open()
        -- Partial read of first record
        local p1 = assert(h.read(6))
        assert(p1 == "6,1,20")
        local p2 = assert(h.read(64))
        assert(p1 .. p2 == "6,1,2000;boot: first\n")

        -- Second record
        local r2 = assert(h.read(64))
        assert(r2 == "4,2,2050;vfs: second\n")

        -- Caught up -> EAGAIN
        local r3, err = h.read(64)
        assert(r3 == nil and err == errno.EAGAIN)

        -- Write injects a new record readable immediately
        assert(h.write("hello kmsg\n") == 11)
        local r4 = assert(h.read(64))
        assert(r4 == "6,3,2050;kmsg: hello kmsg\n")

        -- read_all snapshot contains all 3 records
        local all = kmsg.read_all()
        assert(all:find("boot: first", 1, true) and all:find("kmsg: hello kmsg", 1, true))

        h.close()
        local bad, berr = h.read(16)
        assert(bad == nil and berr == errno.EBADF)
    end)
end

return T
