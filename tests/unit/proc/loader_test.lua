-- tests/unit/proc/loader_test.lua - unit tests for native process loader (M1-06).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local sched = require("kernel.sched")
local proc = require("kernel.proc")
local loader = require("kernel.proc.loader")

local T = {}

local function with_env(fn)
    local m = mock.new()
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init()
    proc.init()
    loader.set_syscall_handler(nil)
    local ok, err = pcall(fn, m)
    loader.set_syscall_handler(nil)
    proc.shutdown()
    sched.shutdown()
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_env(function()
        local ok, err = loader.selftest()
        assert(ok, tostring(err))
    end)
end

function T.sandbox_hides_cc_globals_and_exposes_posix()
    with_env(function()
        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local child = assert(proc.create({ parent = p1, name = "sandbox_check" }))
        local src = [[
            assert(fs == nil, "fs leaked")
            assert(term == nil, "term leaked")
            assert(peripheral == nil, "peripheral leaked")
            assert(os == nil, "os leaked")
            assert(shell == nil, "shell leaked")
            assert(debug == nil, "debug leaked")
            assert(require == nil, "require leaked")
            assert(load == nil, "load leaked")
            assert(type(posix) == "table", "posix missing")
            assert(posix.E.ENOENT == 2, "posix.E missing")
            return 0
        ]]
        assert(loader.load_source(child, src, "sandbox_check"))
        sched.enqueue(child)
        sched.run(10)

        local rpid, rstat = proc.reap(p1, child.pid)
        assert(rpid == child.pid and proc.wexitstatus(rstat) == 0,
            "sandbox_check failed with status " .. tostring(rstat and proc.wexitstatus(rstat)))
    end)
end

function T.coroutine_syscall_bridge_and_errno()
    with_env(function()
        local seen = {}
        loader.set_syscall_handler(function(p, name, a1)
            seen[#seen + 1] = name .. ":" .. tostring(a1)
            if name == "getpid" then
                return p.pid
            elseif name == "_exit" then
                proc.exit(p, proc.encode_exit(a1))
                return nil
            end
            return nil, errno.ENOSYS
        end)

        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local child = assert(proc.create({ parent = p1, name = "sys_user" }))
        local src = [[
            local pid = posix.getpid()
            local r, err = posix.syscall("unknown_call")
            assert(r == nil and err == posix.E.ENOSYS and posix.errno == posix.E.ENOSYS)
            posix._exit(pid + 10)
        ]]
        assert(loader.load_source(child, src, "sys_user"))
        sched.enqueue(child)
        sched.run(20)

        local rpid, rstat = proc.reap(p1, child.pid)
        assert(rpid == child.pid and proc.wexitstatus(rstat) == child.pid + 10)
        assert(seen[1] == "getpid:nil" and seen[2] == "unknown_call:nil")
    end)
end

function T.blocking_syscall_parks_and_resumes_coroutine()
    with_env(function()
        loader.set_syscall_handler(function(p, name, ms)
            if name == "nanosleep" then
                loader.set_resume_result(p, 0)
                sched.sleep_ms(p, ms)
                return nil
            end
            return nil, errno.ENOSYS
        end)

        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local child = assert(proc.create({ parent = p1, name = "sleeper" }))
        local src = [[
            local r = posix.nanosleep(100)
            assert(r == 0, "expected 0 after sleep")
            return 42
        ]]
        assert(loader.load_source(child, src, "sleeper"))
        sched.enqueue(child)
        sched.run(20)

        local rpid, rstat = proc.reap(p1, child.pid)
        assert(rpid == child.pid and proc.wexitstatus(rstat) == 42)
    end)
end

function T.load_file_and_syntax_error_returns_enoexec()
    with_env(function(m)
        local h = assert(m.fs.open("/bin/hi.lua", "w"))
        h.write("local x = ...; return tonumber(x) + 1")
        h.close()

        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local c1 = assert(proc.create({ parent = p1, name = "hi" }))
        assert(loader.load_file(c1, "/bin/hi.lua", { "6" }))
        sched.enqueue(c1)
        sched.run(10)

        local rpid, rstat = proc.reap(p1, c1.pid)
        assert(rpid == c1.pid and proc.wexitstatus(rstat) == 7)

        -- Syntax error -> ENOEXEC
        local c2 = assert(proc.create({ parent = p1, name = "bad" }))
        local ok, err = loader.load_source(c2, "this is not valid lua !!!")
        assert(ok == nil and err == errno.ENOEXEC)

        -- Missing file -> ENOENT
        local ok2, err2 = loader.load_file(c2, "/bin/missing.lua")
        assert(ok2 == nil and err2 == errno.ENOENT)
    end)
end

return T
