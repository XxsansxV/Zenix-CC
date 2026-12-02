-- tests/unit/proc/proc_test.lua - unit tests for kernel/proc/init.lua (M1-05).
-- SPDX-License-Identifier: GPL-3.0-or-later
-- Spec: POSIX.1-2024, <sys/wait.h>, _exit(), waitpid().

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local sched = require("kernel.sched")
local proc = require("kernel.proc")

local T = {}

local function with_env(fn)
    local m = mock.new()
    platform.set(m)
    sched.init()
    proc.init()
    local ok, err = pcall(fn, m)
    proc.shutdown()
    sched.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_env(function()
        local ok, err = proc.selftest()
        assert(ok, tostring(err))
    end)
end

function T.pid_allocation_and_credential_inheritance()
    with_env(function()
        local init_p = assert(proc.create({
            pid = 1, name = "init", uid = 0, gid = 0, groups = { 0, 5 }, cwd = "/etc",
        }))
        assert(proc.is_root(init_p))
        assert(init_p.ppid == 0 and init_p.pgid == 1 and init_p.sid == 1)

        local child = assert(proc.create({ parent = init_p, name = "sh" }))
        assert(child.pid == 2 and child.ppid == 1)
        assert(child.uid == 0 and child.gid == 0 and child.cwd == "/etc")
        assert(#child.groups == 2 and child.groups ~= init_p.groups,
            "groups table must be copied, not aliased")

        local user_p = assert(proc.create({
            parent = child, name = "app", uid = 1000, gid = 1000,
        }))
        assert(not proc.is_root(user_p))
        assert(proc.count() == 3)
        assert(#proc.list() == 3 and proc.list()[3].pid == user_p.pid)
    end)
end

function T.exit_reap_and_wait_status_encoding()
    with_env(function()
        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local p2 = assert(proc.create({ parent = p1, name = "worker" }))

        -- Before exit, reap returns 0 (child still alive)
        local rpid, rstat = proc.reap(p1, p2.pid)
        assert(rpid == 0 and rstat == nil)

        -- Exit with code 7
        assert(proc.exit(p2, proc.encode_exit(7)))
        assert(p2.state == proc.STATE.ZOMBIE)

        rpid, rstat = proc.reap(p1, p2.pid)
        assert(rpid == p2.pid)
        assert(proc.wifexited(rstat) and proc.wexitstatus(rstat) == 7)
        assert(not proc.wifsignaled(rstat))
        assert(proc.get(p2.pid) == nil and proc.count() == 1)

        -- Reaping again returns ECHILD
        local bad, err = proc.reap(p1, -1)
        assert(bad == nil and err == errno.ECHILD)

        -- Signal status encoding check
        local sstat = proc.encode_signal(9)
        assert(proc.wifsignaled(sstat) and proc.wtermsig(sstat) == 9)
        assert(not proc.wifexited(sstat))
    end)
end

function T.orphan_reparenting_to_init_wakes_init()
    with_env(function()
        local p1 = assert(proc.create({ pid = 1, name = "init" }))
        local parent = assert(proc.create({ parent = p1, name = "parent" }))
        local grand = assert(proc.create({ parent = parent, name = "grandchild" }))

        -- Grandchild exits first (zombie under parent), then parent exits without reaping.
        assert(proc.exit(grand, proc.encode_exit(3)))
        assert(proc.exit(parent, proc.encode_exit(0)))

        -- Grandchild must now be reparented to PID 1 (init).
        assert(grand.ppid == 1)
        assert(p1.children[grand.pid] == true)

        -- Init can reap both parent and reparented grandchild.
        local r1, s1 = proc.reap(p1, parent.pid)
        local r2, s2 = proc.reap(p1, grand.pid)
        assert(r1 == parent.pid and proc.wexitstatus(s1) == 0)
        assert(r2 == grand.pid and proc.wexitstatus(s2) == 3)
        assert(proc.count() == 1)
    end)
end

function T.max_procs_enforced_with_eagain()
    with_env(function()
        for i = 1, proc.MAX_PROCS do
            assert(proc.create({ name = "p" .. i }) ~= nil)
        end
        local r, err = proc.create({ name = "overflow" })
        assert(r == nil and err == errno.EAGAIN, "expected EAGAIN at MAX_PROCS")
    end)
end

return T
