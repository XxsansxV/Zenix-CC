-- kernel/proc/init_proc.lua - PID 1 (init) bootstrap and orphan/zombie reaper.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Starts PID 1 as a sandboxed native Lua process that spawns an initial userland
-- program and reaps all direct children and reparented orphans via blocking
-- `posix.waitpid(-1, 0)` (DESIGN.md §5, §10; ROADMAP.md M1-09).

local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local sched = require("kernel.sched")
local proc_mod = require("kernel.proc")
local loader = require("kernel.proc.loader")

local M = {}

-- Default native "hello" source used when no rootfs path is provided (e.g. mock tests).
M.DEFAULT_HELLO_SOURCE = [[
local pid = posix.getpid()
local ppid = posix.getppid()
posix.write(1, "hello from Zenix-CC (pid=" .. tostring(pid)
    .. ", ppid=" .. tostring(ppid) .. ")\n")
posix.nanosleep(0, 200000000)
posix.write(1, "hello: awake, exiting 0\n")
posix._exit(0)
]]

-- Sandboxed native Lua program executed as PID 1 (init).
-- Uses only the `posix` library; spawns initial child(ren) and loops in
-- waitpid(-1, 0) until ECHILD (all children and reparented orphans reaped).
M.INIT_SOURCE = [[
local target = arg[1]
local child_argv = arg[2]
local quiet = (arg[3] == "quiet")

local function say(msg)
    if not quiet then
        posix.write(1, msg .. "\n")
    end
end

if posix.getpid() ~= 1 then
    posix.write(2, "init: must run as PID 1\n")
    posix._exit(1)
end

if target ~= nil then
    local cpid, serr = posix.spawn(target, child_argv)
    if not cpid then
        posix.write(2, "init: failed to spawn initial program (errno="
            .. tostring(serr) .. ")\n")
        posix._exit(1)
    end
    say("init: spawned pid " .. tostring(cpid))
end

local reaped = 0
while true do
    local rpid, rstat = posix.waitpid(-1, 0)
    if rpid == nil then
        if rstat == posix.E.ECHILD then
            say("init: reaped " .. tostring(reaped) .. " child(ren); halting")
            posix._exit(0)
        else
            posix.write(2, "init: waitpid error (errno=" .. tostring(rstat) .. ")\n")
            posix._exit(1)
        end
    else
        reaped = reaped + 1
        local code = bit32.band(bit32.rshift(rstat or 0, 8), 0xFF)
        say("init: reaped pid " .. tostring(rpid) .. " (status=" .. tostring(code) .. ")")
    end
end
]]

--- Create, load, and enqueue PID 1 (init).
-- @param opts table|nil { target = string|table|nil, argv = table|nil, quiet = boolean }
--   If `target` is omitted, defaults to `{ source = M.DEFAULT_HELLO_SOURCE, name = "hello" }`.
-- @return table|nil init_proc
-- @return number|nil err
function M.start(opts)
    opts = opts or {}
    if proc_mod.get(1) ~= nil then
        return nil, errno.EEXIST
    end

    local target = opts.target
    if target == nil and opts.no_default ~= true then
        target = { source = M.DEFAULT_HELLO_SOURCE, name = "hello" }
    end

    local init_p, cerr = proc_mod.create({
        pid = 1,
        name = "init",
        uid = 0,
        gid = 0,
        cwd = "/",
    })
    if not init_p then
        return nil, cerr
    end

    local init_argv = {
        target,
        opts.argv,
        opts.quiet and "quiet" or "verbose",
    }
    local ok, lerr = loader.load_source(init_p, M.INIT_SOURCE, "init", init_argv)
    if not ok then
        proc_mod.exit(init_p, proc_mod.encode_exit(1))
        return nil, lerr
    end

    local eok, eerr = sched.enqueue(init_p)
    if not eok then
        return nil, eerr
    end

    log.info("init", "started PID 1 (init)")
    return init_p
end

--- Initialize module (no-op; PID 1 is started explicitly via M.start()).
-- @return boolean ok
function M.init()
    return true
end

--- Self-test: verify INIT_SOURCE compiles cleanly as valid Lua text.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local chunk, err = load(M.INIT_SOURCE, "init_selftest", "t", {})
    if not chunk then
        return false, "INIT_SOURCE syntax error: " .. tostring(err)
    end
    return true
end

return M
