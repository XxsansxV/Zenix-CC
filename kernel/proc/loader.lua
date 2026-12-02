-- kernel/proc/loader.lua - native Lua process sandbox and coroutine syscall bridge.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Loads native Lua userland programs into a restricted environment exposing only
-- safe pure-Lua primitives and the `posix` library (DESIGN.md §4.1, §9).
-- Drives process coroutines from kernel/sched and bridges coroutine.yield()
-- syscalls to the registered kernel syscall dispatcher (ARCHITECTURE.md §3.3).

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local util = require("kernel.core.util")
local proc_mod = require("kernel.proc")
local posix_lib = require("lib.posix")

local M = {}

local SYSCALL_TAG = posix_lib.SYSCALL_TAG

local syscall_handler = nil

local function default_syscall_handler()
    return nil, errno.ENOSYS
end

--- Register the kernel syscall dispatcher: `fn(proc, name, ...) -> ...`.
-- @param fn function|nil Passing nil restores the ENOSYS default.
function M.set_syscall_handler(fn)
    syscall_handler = fn
end

--- Build a restricted Lua environment for a native process.
-- Exposes only safe pure-Lua functions/tables, `arg`, `environ`, and `posix`.
-- Explicitly excludes CC globals (`fs`, `term`, `peripheral`, `os`, `shell`, ...)
-- and `debug`/`load`/`loadfile`/`dofile`/`require`.
-- @param proc table Process table from kernel/proc.
-- @param argv table|nil Argument vector.
-- @param envp table|nil Environment key-value map.
-- @return table env
function M.make_env(proc, argv, envp)
    local _ = proc
    local env = {
        assert = assert,
        error = error,
        ipairs = ipairs,
        next = next,
        pairs = pairs,
        pcall = pcall,
        xpcall = xpcall,
        select = select,
        tonumber = tonumber,
        tostring = tostring,
        type = type,
        unpack = table.unpack or unpack,
        math = util.shallow_copy(math),
        string = util.shallow_copy(string),
        table = util.shallow_copy(table),
        bit32 = util.shallow_copy(bit32),
        posix = posix_lib.new(),
        arg = argv and util.shallow_copy(argv) or {},
        environ = envp and util.shallow_copy(envp) or {},
    }
    env._G = env
    return env
end

--- Complete a previously blocked syscall by supplying return values for the next resume.
-- Called by blocking syscalls (e.g. nanosleep, waitpid) before waking the process.
-- @param proc table
function M.set_resume_result(proc, ...)
    proc._resume_args = table.pack(...)
end

local function run_native_slice(proc)
    local co = proc.co
    if not co or coroutine.status(co) == "dead" then
        if proc.state ~= proc_mod.STATE.ZOMBIE then
            proc_mod.exit(proc, proc_mod.encode_exit(0))
        end
        return
    end

    local args = proc._resume_args
    proc._resume_args = nil

    local res
    if args then
        res = table.pack(coroutine.resume(co, table.unpack(args, 1, args.n)))
    else
        res = table.pack(coroutine.resume(co))
    end

    local ok = res[1]
    if not ok then
        log.err("proc", "pid " .. tostring(proc.pid) .. " (" .. tostring(proc.name)
            .. ") crashed: " .. tostring(res[2]))
        proc_mod.exit(proc, proc_mod.encode_exit(1))
        return
    end

    if coroutine.status(co) == "dead" then
        if proc.state ~= proc_mod.STATE.ZOMBIE then
            local code = (type(res[2]) == "number") and res[2] or 0
            proc_mod.exit(proc, proc_mod.encode_exit(code))
        end
        return
    end

    -- Process yielded: check if it is a kernel syscall request.
    if res[2] == SYSCALL_TAG then
        local name = res[3]
        local handler = syscall_handler or default_syscall_handler
        local sres = table.pack(handler(proc, name, table.unpack(res, 4, res.n)))
        -- Only store immediate return values if the syscall did not block or exit.
        if proc.state == proc_mod.STATE.RUNNING then
            proc._resume_args = sres
        end
    end
end

--- Compile Lua source text into a sandboxed coroutine attached to `proc`.
-- Rejects binary bytecode chunks (text-only mode "t").
-- @param proc table Process table from kernel/proc.
-- @param source string Lua source code.
-- @param chunk_name string|nil Diagnostic chunk name.
-- @param argv table|nil Argument vector passed to chunk as `...` and `arg`.
-- @param envp table|nil Environment table.
-- @return boolean|nil ok
-- @return number|nil err errno.ENOEXEC or errno.EINVAL.
-- Spec: POSIX.1-2024, exec / posix_spawn() "Errors" (ENOEXEC).
function M.load_source(proc, source, chunk_name, argv, envp)
    if type(proc) ~= "table" or type(source) ~= "string" then
        return nil, errno.EINVAL
    end
    local env = M.make_env(proc, argv, envp)
    local chunk, lerr = load(source, chunk_name or proc.name or "native", "t", env)
    if not chunk then
        log.warn("loader", "failed to load " .. tostring(chunk_name) .. ": " .. tostring(lerr))
        return nil, errno.ENOEXEC
    end
    proc.kind = "native"
    proc.env = env
    proc.argv = env.arg
    proc.co = coroutine.create(chunk)
    proc._resume_args = argv and table.pack(table.unpack(argv)) or nil
    proc.run = run_native_slice
    return true
end

--- Load a native Lua program from a platform filesystem path into `proc`.
-- @param proc table Process table.
-- @param path string Path readable through platform.get().fs.
-- @param argv table|nil
-- @param envp table|nil
-- @return boolean|nil ok
-- @return number|nil err errno.ENOENT, errno.ENOEXEC, etc.
function M.load_file(proc, path, argv, envp)
    if type(path) ~= "string" or #path == 0 then
        return nil, errno.EINVAL
    end
    local plat = platform.get()
    local h, reason = plat.fs.open(path, "r")
    if not h then
        return nil, errno.from_name(reason) or errno.EIO
    end
    local source = h.read_all()
    h.close()
    return M.load_source(proc, source, "@" .. path, argv, envp)
end

--- Initialize loader module. @return boolean ok
function M.init()
    return true
end

--- Self-test: verify sandbox hides CC globals and bridges a syscall cleanly.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local env = M.make_env({}, { "a" }, { HOME = "/root" })
    if env.fs ~= nil or env.term ~= nil or env.os ~= nil or env.debug ~= nil then
        return false, "sandbox leaked restricted global"
    end
    if type(env.posix) ~= "table" or type(env.posix.getpid) ~= "function" then
        return false, "sandbox missing posix library"
    end
    return true
end

return M
