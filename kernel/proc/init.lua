-- kernel/proc/init.lua - process table, PID allocation, credentials, and lifecycle.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Implements the Process structure from ARCHITECTURE.md §3.2:
--   pid, ppid, pgid, sid, uid, gid, euid, egid, suid, sgid, groups,
--   state (READY | RUNNING | SLEEPING | STOPPED | ZOMBIE), kind ("native" | "vm"),
--   fdtable, cwd, root, umask, sigmask, sigpending, sighandlers,
--   exit_status, children, wait_channel, child_waitq.
--
-- Resource budgets (ARCHITECTURE.md §8):
--   * MAX_PROCS = 128 simultaneous process table entries (returns EAGAIN when full)
--   * PID_MAX   = 32768 (wraps to 2; PID 1 is reserved for init)
-- Spec: POSIX.1-2024, <sys/wait.h>, _exit(), waitpid().

local errno = require("kernel.core.errno")
local util = require("kernel.core.util")
local waitq = require("kernel.sched.waitq")
local sched = require("kernel.sched")

local M = {}

M.MAX_PROCS = 128
M.PID_MAX   = 32768

M.STATE = {
    READY    = "READY",
    RUNNING  = "RUNNING",
    SLEEPING = "SLEEPING",
    STOPPED  = "STOPPED",
    ZOMBIE   = "ZOMBIE",
}

local VALID_STATES = {
    READY = true,
    RUNNING = true,
    SLEEPING = true,
    STOPPED = true,
    ZOMBIE = true,
}

local VALID_KINDS = {
    native = true,
    vm = true,
}

local procs = {}      -- pid -> Process
local proc_count = 0
local next_pid = 1

----------------------------------------------------------------------------
-- POSIX wait status helpers (POSIX.1-2024, <sys/wait.h>)
----------------------------------------------------------------------------

--- Encode a normal exit code (0..255) into a POSIX wait status word.
function M.encode_exit(code)
    return bit32.lshift(bit32.band(tonumber(code) or 0, 0xFF), 8)
end

--- Encode a terminating signal number (1..127) into a POSIX wait status word.
function M.encode_signal(sig)
    return bit32.band(tonumber(sig) or 0, 0x7F)
end

--- True if wait status represents a normal _exit() termination.
function M.wifexited(status)
    return bit32.band(status, 0x7F) == 0
end

--- Extract exit code (0..255) from a normal exit wait status.
function M.wexitstatus(status)
    return bit32.band(bit32.rshift(status, 8), 0xFF)
end

--- True if wait status represents termination by a signal.
function M.wifsignaled(status)
    local sig = bit32.band(status, 0x7F)
    return sig ~= 0 and sig ~= 0x7F
end

--- Extract terminating signal number from a signaled wait status.
function M.wtermsig(status)
    return bit32.band(status, 0x7F)
end

----------------------------------------------------------------------------
-- Lifecycle and table management
----------------------------------------------------------------------------

--- Initialize or reset the process table.
-- @return boolean ok
function M.init()
    procs = {}
    proc_count = 0
    next_pid = 1
    return true
end

--- Shut down process table, releasing references.
-- @return boolean ok
function M.shutdown()
    procs = {}
    proc_count = 0
    return true
end

local function alloc_pid()
    -- Bounded scan over PID space; returns nil if completely exhausted.
    for _ = 1, M.PID_MAX do
        local candidate = next_pid
        next_pid = (next_pid >= M.PID_MAX) and 2 or (next_pid + 1)
        if procs[candidate] == nil then
            return candidate
        end
    end
    return nil
end

--- Create and register a new Process entry.
-- @param opts table|nil { kind = "native"|"vm", parent = proc|nil, ppid = number|nil,
--                         pid = number|nil, name = string|nil, uid, gid, euid, egid,
--                         groups, cwd, root, umask, run = function|nil }
-- @return table|nil proc
-- @return number|nil err errno.EAGAIN (table full) or errno.EINVAL.
-- Spec: POSIX.1-2024, posix_spawn() / fork() "Errors" (EAGAIN).
function M.create(opts)
    opts = opts or {}
    if proc_count >= M.MAX_PROCS then
        return nil, errno.EAGAIN
    end
    local kind = opts.kind or "native"
    if not VALID_KINDS[kind] then
        return nil, errno.EINVAL
    end

    local parent = opts.parent
    if not parent and opts.ppid and opts.ppid > 0 then
        parent = procs[opts.ppid]
    end

    local pid = opts.pid
    if pid ~= nil then
        if not util.is_integer(pid) or pid < 1 or pid > M.PID_MAX or procs[pid] ~= nil then
            return nil, errno.EINVAL
        end
        if pid >= next_pid then
            next_pid = (pid >= M.PID_MAX) and 2 or (pid + 1)
        end
    else
        pid = alloc_pid()
        if not pid then
            return nil, errno.EAGAIN
        end
    end

    local ppid = parent and parent.pid or (opts.ppid or 0)
    local uid = opts.uid ~= nil and opts.uid or (parent and parent.uid or 0)
    local gid = opts.gid ~= nil and opts.gid or (parent and parent.gid or 0)
    local euid
    if opts.euid ~= nil then
        euid = opts.euid
    elseif opts.uid ~= nil then
        euid = uid
    else
        euid = parent and parent.euid or uid
    end
    local egid
    if opts.egid ~= nil then
        egid = opts.egid
    elseif opts.gid ~= nil then
        egid = gid
    else
        egid = parent and parent.egid or gid
    end
    local groups = opts.groups and util.shallow_copy(opts.groups)
        or (parent and util.shallow_copy(parent.groups) or {})

    local proc = {
        id = pid,  -- alias used by kernel/sched diagnostics
        pid = pid,
        ppid = ppid,
        pgid = opts.pgid or (parent and parent.pgid or pid),
        sid = opts.sid or (parent and parent.sid or pid),

        uid = uid,
        gid = gid,
        euid = euid,
        egid = egid,
        suid = euid,
        sgid = egid,
        groups = groups,

        state = M.STATE.READY,
        kind = kind,
        name = opts.name or ("proc-" .. tostring(pid)),

        fdtable = opts.fdtable or {},
        cwd = opts.cwd or (parent and parent.cwd or "/"),
        root = opts.root or (parent and parent.root or "/"),
        umask = opts.umask ~= nil and opts.umask or (parent and parent.umask or 0x12),

        sigmask = parent and parent.sigmask or 0,
        sigpending = 0,
        sighandlers = {},

        exit_status = nil,
        children = {},
        wait_channel = nil,
        child_waitq = waitq.new("child:" .. tostring(pid)),
        run = opts.run,
    }

    procs[pid] = proc
    proc_count = proc_count + 1
    if parent then
        parent.children[pid] = true
    end
    return proc
end

--- Look up a process by PID.
-- @param pid number
-- @return table|nil proc
function M.get(pid)
    return procs[pid]
end

--- Return total number of live + zombie entries in the process table.
-- @return number
function M.count()
    return proc_count
end

--- Return an array of all processes sorted by PID.
-- @return table list
function M.list()
    local pids = {}
    for pid in pairs(procs) do
        pids[#pids + 1] = pid
    end
    table.sort(pids)
    local out = {}
    for i = 1, #pids do
        out[i] = procs[pids[i]]
    end
    return out
end

--- True iff the process has effective root privileges (euid == 0).
-- @param proc table
-- @return boolean
function M.is_root(proc)
    return type(proc) == "table" and proc.euid == 0
end

--- Transition a process to a validated state.
-- @param proc table
-- @param new_state string One of M.STATE.*
-- @return boolean|nil ok
-- @return number|nil err errno.EINVAL
function M.set_state(proc, new_state)
    if type(proc) ~= "table" or not VALID_STATES[new_state] then
        return nil, errno.EINVAL
    end
    proc.state = new_state
    return true
end

--- Terminate `proc` with POSIX wait `status`, reparent orphans to PID 1, and wake parent.
-- @param proc table
-- @param status number Encoded POSIX wait status (default encode_exit(0)).
-- @return boolean|nil ok
-- @return number|nil err errno.EINVAL
-- Spec: POSIX.1-2024, _exit(), "Description" (orphan reparenting & parent notification).
function M.exit(proc, status)
    if type(proc) ~= "table" or procs[proc.pid] ~= proc then
        return nil, errno.EINVAL
    end
    if proc.state == M.STATE.ZOMBIE then
        return true
    end

    sched.remove(proc)
    if proc.wait_channel and type(proc.wait_channel.remove) == "function" then
        proc.wait_channel:remove(proc)
    end

    proc.exit_status = (status ~= nil) and status or M.encode_exit(0)
    proc.state = M.STATE.ZOMBIE

    -- Reparent all children to PID 1 (init) if init exists and is not this process.
    local init_proc = procs[1]
    local reparented_zombie = false
    for cpid in pairs(proc.children) do
        local child = procs[cpid]
        proc.children[cpid] = nil
        if child then
            if init_proc and init_proc ~= proc then
                child.ppid = 1
                init_proc.children[cpid] = true
                if child.state == M.STATE.ZOMBIE then
                    reparented_zombie = true
                end
            else
                child.ppid = 0
            end
        end
    end
    if reparented_zombie and init_proc then
        init_proc.child_waitq:wake_all("child_exit")
    end

    -- Notify parent so any blocked waitpid() wakes up; if PID 1 exits, halt scheduler.
    if proc.pid == 1 then
        sched.stop()
    else
        local parent = procs[proc.ppid]
        if parent and parent.child_waitq then
            parent.child_waitq:wake_all("child_exit")
        end
    end
    return true
end

--- Non-blocking reap of a ZOMBIE child of `parent`.
-- @param parent table Parent process.
-- @param target_pid number|nil -1 or nil for any child; > 0 for specific child PID.
-- @return number|nil pid Reaped child PID, 0 if matching child(ren) are still alive,
--                        or nil on error.
-- @return number|nil status_or_err Exit status if pid > 0, nil if pid == 0,
--                                  or errno.ECHILD / errno.EINVAL if pid == nil.
-- Spec: POSIX.1-2024, waitpid().
function M.reap(parent, target_pid)
    if type(parent) ~= "table" then
        return nil, errno.EINVAL
    end
    local want = target_pid or -1
    if want > 0 then
        if not parent.children[want] then
            return nil, errno.ECHILD
        end
        local child = procs[want]
        if not child then
            parent.children[want] = nil
            return nil, errno.ECHILD
        end
        if child.state ~= M.STATE.ZOMBIE then
            return 0, nil
        end
        local status = child.exit_status
        parent.children[want] = nil
        procs[want] = nil
        proc_count = proc_count - 1
        return want, status
    end

    -- want == -1 (any child)
    local has_child = false
    local child_pids = {}
    for cpid in pairs(parent.children) do
        has_child = true
        child_pids[#child_pids + 1] = cpid
    end
    if not has_child then
        return nil, errno.ECHILD
    end
    table.sort(child_pids)
    for _, cpid in ipairs(child_pids) do
        local child = procs[cpid]
        if child and child.state == M.STATE.ZOMBIE then
            local status = child.exit_status
            parent.children[cpid] = nil
            procs[cpid] = nil
            proc_count = proc_count - 1
            return cpid, status
        end
    end
    return 0, nil
end

--- Self-test: verify PID allocation, credential inheritance, exit, and reaping.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local saved_procs, saved_count, saved_next = procs, proc_count, next_pid
    M.init()

    local p1 = M.create({ pid = 1, name = "init", uid = 0, gid = 0 })
    local p2 = M.create({ parent = p1, name = "child", uid = 1000, gid = 1000 })
    local ok = p1 ~= nil and p2 ~= nil and p2.ppid == 1 and p2.uid == 1000
    if ok then
        M.exit(p2, M.encode_exit(42))
        local rpid, rstat = M.reap(p1, -1)
        ok = (rpid == p2.pid and M.wifexited(rstat) and M.wexitstatus(rstat) == 42)
    end

    procs, proc_count, next_pid = saved_procs, saved_count, saved_next
    if not ok then
        return false, "process create/exit/reap selftest failed"
    end
    return true
end

return M
