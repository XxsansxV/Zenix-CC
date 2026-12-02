-- lib/posix/init.lua - native Lua POSIX userland library (Tier T1).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Exposed as the sole OS interface (`posix`) inside native Lua processes
-- (DESIGN.md §4.1, ARCHITECTURE.md §3.3). Wraps coroutine.yield(SYSCALL_TAG, ...)
-- so userland code never yields directly to the kernel.

local errno = require("kernel.core.errno")

local M = {}

-- Opaque sentinel table identifying a kernel syscall yield.
M.SYSCALL_TAG = {}

-- Read-only snapshot of symbolic errno constants exposed as posix.E.
local ERRNO_CONSTS = {}
for k, v in pairs(errno) do
    if type(v) == "number" then
        ERRNO_CONSTS[k] = v
    end
end

local function make_readonly_errno()
    return setmetatable({}, {
        __index = ERRNO_CONSTS,
        __newindex = function()
            error("posix.E is read-only", 2)
        end,
    })
end

--- Create a per-process `posix` library table backed by coroutine-yield syscalls.
-- @param yield_fn function|nil Optional override for testing (default coroutine.yield).
-- @return table posix
function M.new(yield_fn)
    local do_yield = yield_fn or coroutine.yield
    local P = {
        errno = 0,
        E = make_readonly_errno(),
        WNOHANG = 1,
        CLOCK_REALTIME = 0,
        CLOCK_MONOTONIC = 1,
    }

    --- Invoke a kernel syscall by name, updating `posix.errno` on failure.
    -- @param name string Syscall name.
    -- @return any ... Syscall return values, or (nil, errno_code) on error.
    function P.syscall(name, ...)
        local res = table.pack(do_yield(M.SYSCALL_TAG, name, ...))
        if res[1] == nil and type(res[2]) == "number" then
            P.errno = res[2]
        end
        return table.unpack(res, 1, res.n)
    end

    --- Return current process ID (POSIX.1-2024, getpid()).
    function P.getpid()
        return P.syscall("getpid")
    end

    --- Return parent process ID (POSIX.1-2024, getppid()).
    function P.getppid()
        return P.syscall("getppid")
    end

    --- Terminate calling process immediately with exit `status` (POSIX.1-2024, _exit()).
    function P._exit(status)
        return P.syscall("_exit", status)
    end

    --- Spawn a child native process (Zenix-CC native deviation; DESIGN.md §4.1).
    function P.spawn(path_or_opts, argv, envp)
        return P.syscall("spawn", path_or_opts, argv, envp)
    end
    P.posix_spawn = P.spawn

    --- Wait for child process state change (POSIX.1-2024, waitpid()).
    function P.waitpid(pid, options)
        return P.syscall("waitpid", pid, options)
    end

    --- Sleep for `sec` seconds + `nsec` nanoseconds (POSIX.1-2024, nanosleep()).
    function P.nanosleep(sec, nsec)
        return P.syscall("nanosleep", sec, nsec)
    end

    --- Read clock time (POSIX.1-2024, clock_gettime()).
    function P.clock_gettime(clock_id)
        return P.syscall("clock_gettime", clock_id)
    end

    --- Write `data` to file descriptor `fd` (POSIX.1-2024, write()).
    function P.write(fd, data)
        return P.syscall("write", fd, data)
    end

    --- Read up to `count` bytes from file descriptor `fd` (POSIX.1-2024, read()).
    function P.read(fd, count)
        return P.syscall("read", fd, count)
    end

    return P
end

return M
