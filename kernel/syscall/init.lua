-- kernel/syscall/init.lua - syscall dispatcher, argument validation, and M1 syscalls.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- All user-supplied syscall arguments are validated here before reaching kernel
-- subsystems (AGENTS.md §3.3). Kernel code never throws into user space; failures
-- return `nil, errno.<NAME>` (ARCHITECTURE.md §3.3).
--
-- M1-07 syscalls: getpid, getppid, _exit, spawn/posix_spawn, waitpid, nanosleep,
-- clock_gettime. Additional syscalls register via `syscall.register(name, fn)`.

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local util = require("kernel.core.util")
local sched = require("kernel.sched")
local proc_mod = require("kernel.proc")
local loader = require("kernel.proc.loader")

local M = {}

M.WNOHANG         = 1
M.CLOCK_REALTIME  = 0
M.CLOCK_MONOTONIC = 1

local table_by_name = {}

--- Register a syscall handler `fn(proc, ...)`.
-- @param name string Syscall name.
-- @param fn function Handler.
-- @return boolean|nil ok
-- @return number|nil err errno.EINVAL
function M.register(name, fn)
    if type(name) ~= "string" or #name == 0 or type(fn) ~= "function" then
        return nil, errno.EINVAL
    end
    table_by_name[name] = fn
    return true
end

----------------------------------------------------------------------------
-- M1-07 core syscalls
----------------------------------------------------------------------------

--- POSIX.1-2024, getpid().
local function sys_getpid(proc)
    return proc.pid
end

--- POSIX.1-2024, getppid().
local function sys_getppid(proc)
    return proc.ppid
end

--- POSIX.1-2024, _exit().
local function sys_exit(proc, status)
    local code = 0
    if status ~= nil then
        if not util.is_integer(status) then
            code = 1
        else
            code = status
        end
    end
    proc_mod.exit(proc, proc_mod.encode_exit(code))
    return nil
end

--- Native spawn/posix_spawn (DESIGN.md §4.1 deviation for native Lua processes).
-- Accepts either a path string or a table `{ path = ..., source = ..., name = ... }`.
local function sys_spawn(proc, target, argv, envp)
    local path, source, name
    if type(target) == "string" then
        if #target == 0 then
            return nil, errno.EINVAL
        end
        path = target
        name = target
    elseif type(target) == "table" then
        if type(target.path) == "string" and #target.path > 0 then
            path = target.path
            name = target.name or target.path
        elseif type(target.source) == "string" then
            source = target.source
            name = target.name or "spawned"
        else
            return nil, errno.EINVAL
        end
    else
        return nil, errno.EINVAL
    end

    if argv ~= nil and type(argv) ~= "table" then
        return nil, errno.EINVAL
    end
    if envp ~= nil and type(envp) ~= "table" then
        return nil, errno.EINVAL
    end

    local child, cerr = proc_mod.create({
        parent = proc,
        kind = "native",
        name = name,
    })
    if not child then
        return nil, cerr
    end

    local ok, lerr
    if source ~= nil then
        ok, lerr = loader.load_source(child, source, name, argv, envp)
    else
        ok, lerr = loader.load_file(child, path, argv, envp)
    end
    if not ok then
        -- Clean up failed child so no phantom zombie remains in process table.
        proc_mod.exit(child, proc_mod.encode_exit(127))
        proc_mod.reap(proc, child.pid)
        return nil, lerr
    end

    local eok, eerr = sched.enqueue(child)
    if not eok then
        proc_mod.exit(child, proc_mod.encode_exit(127))
        proc_mod.reap(proc, child.pid)
        return nil, eerr
    end
    return child.pid
end

local function arm_waitpid_block(proc, want_pid)
    sched.remove(proc)
    proc.child_waitq:add(proc, function(woken)
        local rpid, rstat = proc_mod.reap(woken, want_pid)
        if rpid == nil then
            loader.set_resume_result(woken, nil, rstat)
            sched.enqueue(woken)
        elseif rpid > 0 then
            loader.set_resume_result(woken, rpid, rstat)
            sched.enqueue(woken)
        else
            -- Another child exited, not the specific PID we are waiting on; re-park.
            arm_waitpid_block(woken, want_pid)
        end
    end)
end

--- POSIX.1-2024, waitpid().
-- Supports pid == -1 (any child) and pid > 0 (specific child), plus WNOHANG.
local function sys_waitpid(proc, pid, options)
    local want = (pid == nil) and -1 or pid
    if not util.is_integer(want) then
        return nil, errno.EINVAL
    end
    if want == 0 or want < -1 then
        -- Process-group waits arrive with M3-05.
        return nil, errno.ENOSYS
    end

    local opts = (options == nil) and 0 or options
    if not util.is_integer(opts) or opts < 0 or bit32.band(opts, bit32.bnot(M.WNOHANG)) ~= 0 then
        return nil, errno.EINVAL
    end

    local rpid, rstat = proc_mod.reap(proc, want)
    if rpid == nil then
        return nil, rstat
    end
    if rpid > 0 then
        return rpid, rstat
    end
    if bit32.band(opts, M.WNOHANG) ~= 0 then
        return 0, nil
    end

    arm_waitpid_block(proc, want)
    return nil
end

--- POSIX.1-2024, nanosleep().
-- Validates sec >= 0 and 0 <= nsec <= 999,999,999 (EINVAL otherwise).
local function sys_nanosleep(proc, sec, nsec)
    local s = (sec == nil) and 0 or sec
    local ns = (nsec == nil) and 0 or nsec
    if type(s) ~= "number" or s ~= s or s == math.huge or s < 0 then
        return nil, errno.EINVAL
    end
    if type(ns) ~= "number" or ns ~= ns or ns == math.huge or ns < 0 or ns >= 1000000000 then
        return nil, errno.EINVAL
    end
    local delay_ms = math.floor(s * 1000 + ns / 1000000 + 0.5)
    if delay_ms <= 0 then
        return 0
    end
    loader.set_resume_result(proc, 0)
    local ok, err = sched.sleep_ms(proc, delay_ms)
    if not ok then
        loader.set_resume_result(proc, nil, err)
        return nil, err
    end
    return nil
end

--- POSIX.1-2024, clock_gettime().
-- Returns (sec, nsec) for CLOCK_REALTIME (0) or CLOCK_MONOTONIC (1).
local function sys_clock_gettime(_, clock_id)
    local plat = platform.get()
    if clock_id == M.CLOCK_REALTIME then
        local ms = plat.epoch_ms()
        local sec = math.floor(ms / 1000)
        local nsec = (ms - sec * 1000) * 1000000
        return sec, nsec
    elseif clock_id == M.CLOCK_MONOTONIC then
        local c = plat.clock()
        local sec = math.floor(c)
        local nsec = math.floor((c - sec) * 1000000000 + 0.5)
        if nsec >= 1000000000 then
            sec = sec + 1
            nsec = nsec - 1000000000
        end
        return sec, nsec
    end
    return nil, errno.EINVAL
end

--- Dispatch a syscall from `proc` by `name`. Never throws into user space.
-- @param proc table Calling process.
-- @param name string Syscall name.
-- @return any ... Syscall return values, or (nil, errno_code).
function M.dispatch(proc, name, ...)
    if type(name) ~= "string" then
        return nil, errno.EINVAL
    end
    local fn = table_by_name[name]
    if not fn then
        return nil, errno.ENOSYS
    end
    local res = table.pack(pcall(fn, proc, ...))
    if not res[1] then
        log.err("syscall", "internal error in '" .. name .. "' (pid "
            .. tostring(proc and proc.pid) .. "): " .. tostring(res[2]))
        return nil, errno.EIO
    end
    return table.unpack(res, 2, res.n)
end

--- Initialize syscall table and bind it to the native process loader.
-- @return boolean ok
function M.init()
    table_by_name = {}
    M.register("getpid", sys_getpid)
    M.register("getppid", sys_getppid)
    M.register("_exit", sys_exit)
    M.register("spawn", sys_spawn)
    M.register("posix_spawn", sys_spawn)
    M.register("waitpid", sys_waitpid)
    M.register("nanosleep", sys_nanosleep)
    M.register("clock_gettime", sys_clock_gettime)
    loader.set_syscall_handler(M.dispatch)
    return true
end

--- Shut down syscall dispatcher.
-- @return boolean ok
function M.shutdown()
    loader.set_syscall_handler(nil)
    table_by_name = {}
    return true
end

--- Self-test: verify getpid and unknown syscall ENOSYS.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local dummy = { pid = 99, ppid = 1 }
    if M.dispatch(dummy, "getpid") ~= 99 or M.dispatch(dummy, "getppid") ~= 1 then
        return false, "getpid/getppid dispatch failed"
    end
    local r, err = M.dispatch(dummy, "__nonexistent__")
    if r ~= nil or err ~= errno.ENOSYS then
        return false, "unknown syscall did not return ENOSYS"
    end
    return true
end

return M
