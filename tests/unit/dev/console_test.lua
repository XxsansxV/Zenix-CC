-- tests/unit/dev/console_test.lua - unit tests for kernel/dev/console.lua (M1-08).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local timer = require("kernel.sched.timer")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local loader = require("kernel.proc.loader")
local syscall = require("kernel.syscall")
local console = require("kernel.dev.console")

local T = {}

local function with_kernel(fn)
    local m = mock.new()
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init()
    proc.init()
    syscall.init()
    console.init({ echo = true })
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
        local ok, err = console.selftest()
        assert(ok, tostring(err))
    end)
end

function T.line_editing_backspace_enter_and_partial_reads()
    with_kernel(function(m)
        local keys = m.info().keys
        -- No completed line yet -> EAGAIN
        local r, err = console.read_nb(16)
        assert(r == nil and err == errno.EAGAIN)

        -- Type "hix<BS>!\n"
        event.dispatch("char", "h")
        event.dispatch("char", "i")
        event.dispatch("char", "x")
        event.dispatch("key", keys.backspace)
        event.dispatch("char", "!")
        event.dispatch("key", keys.enter)

        -- Partial read of 2 bytes, then remainder
        assert(console.read_nb(2) == "hi")
        assert(console.read_nb(10) == "!\n")
        local r2, err2 = console.read_nb(1)
        assert(r2 == nil and err2 == errno.EAGAIN)
    end)
end

function T.native_process_blocking_read_and_write_syscalls()
    with_kernel(function(m)
        local keys = m.info().keys
        local p = assert(proc.create({ pid = 1, name = "echo_app" }))
        local src = [[
            local n = posix.write(1, "prompt> ")
            assert(n == 8)
            local line = posix.read(0, 64)
            assert(line == "ok\n", "unexpected line: " .. tostring(line))
            posix.write(2, "got:" .. line)
            -- Invalid fd -> EBADF
            local r, e = posix.write(9, "x")
            assert(r == nil and e == posix.E.EBADF)
            posix._exit(0)
        ]]
        assert(loader.load_source(p, src, "echo_app"))
        sched.enqueue(p)

        -- Deliver keystrokes after 20ms so the process blocks on posix.read(0).
        timer.after(20, function()
            m.queue("char", "o")
            m.queue("char", "k")
            m.queue("key", keys.enter)
        end)

        sched.run(30)
        assert(p.state == proc.STATE.ZOMBIE and proc.wexitstatus(p.exit_status) == 0)
        local out = m.mock.console_text()
        assert(out:find("prompt> ", 1, true), "stdout missing")
        assert(out:find("got:ok\n", 1, true), "stderr reply missing")
    end)
end

return T
