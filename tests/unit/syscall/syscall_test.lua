-- tests/unit/syscall/syscall_test.lua - unit tests for kernel/syscall (M1-07).
-- SPDX-License-Identifier: GPL-3.0-or-later
-- Spec: POSIX.1-2024, getpid(), getppid(), _exit(), waitpid(), nanosleep(), clock_gettime().

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local loader = require("kernel.proc.loader")
local syscall = require("kernel.syscall")

local T = {}

local function with_kernel(fn)
    local m = mock.new({ epoch_ms = 5000 })
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init()
    proc.init()
    syscall.init()
    local ok, err = pcall(fn, m)
    syscall.shutdown()
    proc.shutdown()
    sched.shutdown()
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_kernel(function()
        local ok, err = syscall.selftest()
        assert(ok, tostring(err))
    end)
end

function T.spawn_sleep_exit_and_blocking_waitpid()
    with_kernel(function(m)
        -- Write a child program to virtual fs that sleeps 200ms and exits with code 17.
        local h = assert(m.fs.open("/bin/child.lua", "w"))
        h.write([[
            local pid = posix.getpid()
            local ppid = posix.getppid()
            assert(pid > 1 and ppid == 1)
            local r = posix.nanosleep(0, 200000000) -- 200 ms
            assert(r == 0)
            posix._exit(17)
        ]])
        h.close()

        local parent = assert(proc.create({ pid = 1, name = "init" }))
        local parent_src = [[
            local t0_s, t0_ns = posix.clock_gettime(posix.CLOCK_REALTIME)
            local cpid, serr = posix.spawn("/bin/child.lua")
            assert(cpid and cpid > 1, "spawn failed: " .. tostring(serr))

            -- Non-blocking WNOHANG while child is sleeping returns 0.
            local wp0 = posix.waitpid(cpid, posix.WNOHANG)
            assert(wp0 == 0, "expected WNOHANG=0, got " .. tostring(wp0))

            -- Blocking waitpid parks until child finishes sleeping and exits.
            local rpid, rstat = posix.waitpid(cpid, 0)
            assert(rpid == cpid, "wrong reaped pid")
            local code = bit32.band(bit32.rshift(rstat, 8), 0xFF)
            assert(code == 17, "expected exit code 17, got " .. tostring(code))

            local t1_s, t1_ns = posix.clock_gettime(posix.CLOCK_REALTIME)
            local dt_ms = (t1_s - t0_s) * 1000 + math.floor((t1_ns - t0_ns) / 1000000)
            assert(dt_ms >= 200, "expected >=200ms elapsed, got " .. tostring(dt_ms))
            posix._exit(0)
        ]]
        assert(loader.load_source(parent, parent_src, "init"))
        sched.enqueue(parent)
        sched.run(50)

        assert(parent.state == proc.STATE.ZOMBIE)
        assert(proc.wexitstatus(parent.exit_status) == 0,
            "parent failed with exit " .. tostring(proc.wexitstatus(parent.exit_status)))
        assert(proc.count() == 1, "child should be reaped from process table")
    end)
end

function T.argument_validation_returns_einval_and_echild()
    with_kernel(function()
        local p = assert(proc.create({ pid = 1, name = "validator" }))
        local src = [[
            local r, e
            r, e = posix.nanosleep(-1, 0)
            assert(r == nil and e == posix.E.EINVAL, "neg sec")
            r, e = posix.nanosleep(0, 1000000000)
            assert(r == nil and e == posix.E.EINVAL, "nsec >= 1e9")
            r, e = posix.clock_gettime(99)
            assert(r == nil and e == posix.E.EINVAL, "bad clock_id")
            r, e = posix.waitpid(-1, 999)
            assert(r == nil and e == posix.E.EINVAL, "bad waitpid options")
            r, e = posix.waitpid(-1, 0)
            assert(r == nil and e == posix.E.ECHILD, "no children -> ECHILD")
            r, e = posix.spawn("")
            assert(r == nil and e == posix.E.EINVAL, "empty path")
            r, e = posix.spawn("/bin/does-not-exist.lua")
            assert(r == nil and e == posix.E.ENOENT, "missing path -> ENOENT")
            posix._exit(0)
        ]]
        assert(loader.load_source(p, src, "validator"))
        sched.enqueue(p)
        sched.run(30)

        assert(p.state == proc.STATE.ZOMBIE and proc.wexitstatus(p.exit_status) == 0)
        assert(proc.count() == 1, "failed spawn must not leak process entry")
    end)
end

function T.clock_gettime_realtime_and_monotonic()
    with_kernel(function(m)
        m.mock.advance(1250)
        local p = assert(proc.create({ pid = 1, name = "clk" }))
        local s1, ns1 = syscall.dispatch(p, "clock_gettime", syscall.CLOCK_REALTIME)
        assert(s1 == 6 and ns1 == 250000000,
            "realtime mismatch: " .. tostring(s1) .. "," .. tostring(ns1))
        local s2, ns2 = syscall.dispatch(p, "clock_gettime", syscall.CLOCK_MONOTONIC)
        assert(s2 == 1 and ns2 == 250000000,
            "monotonic mismatch: " .. tostring(s2) .. "," .. tostring(ns2))
    end)
end

return T
