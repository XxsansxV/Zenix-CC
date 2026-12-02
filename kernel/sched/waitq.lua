-- kernel/sched/waitq.lua - FIFO wait queues for blocking kernel tasks/processes.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Blocking syscalls (sleep, pipe, socket, tty, waitpid) park tasks on a wait queue
-- instead of busy-waiting (AGENTS.md §3.2, ARCHITECTURE.md §3.4).
-- Resource budget (ARCHITECTURE.md §8): MAX_WAITERS = 256 per queue.

local errno = require("kernel.core.errno")

local M = {}

M.MAX_WAITERS = 256

local WaitQueue = {}
WaitQueue.__index = WaitQueue

--- Create a new FIFO wait queue.
-- @param name string|nil Optional diagnostic label (e.g. "pipe:3", "child_exit").
-- @return table wq
function M.new(name)
    return setmetatable({
        name = name or "waitq",
        waiters = {},  -- array of { task = task, wake_cb = fn|nil }
    }, WaitQueue)
end

--- Park `task` at the tail of this wait queue.
-- Sets `task.state = "SLEEPING"` and `task.wait_channel = self`.
-- @param task table Task/process table.
-- @param wake_cb function|nil Optional `wake_cb(task, reason)` called on wakeup.
-- @return boolean|nil ok
-- @return number|nil err errno.EINVAL or errno.ENOMEM.
function WaitQueue:add(task, wake_cb)
    if type(task) ~= "table" then
        return nil, errno.EINVAL
    end
    if wake_cb ~= nil and type(wake_cb) ~= "function" then
        return nil, errno.EINVAL
    end
    -- Prevent duplicate entry on the same queue.
    for i = 1, #self.waiters do
        if self.waiters[i].task == task then
            return true
        end
    end
    if #self.waiters >= M.MAX_WAITERS then
        return nil, errno.ENOMEM
    end
    task.state = "SLEEPING"
    task.wait_channel = self
    self.waiters[#self.waiters + 1] = { task = task, wake_cb = wake_cb }
    return true
end

--- Remove `task` from this wait queue without invoking its wake callback.
-- @param task table
-- @return boolean removed True if task was present and removed.
function WaitQueue:remove(task)
    for i = 1, #self.waiters do
        if self.waiters[i].task == task then
            table.remove(self.waiters, i)
            if task.wait_channel == self then
                task.wait_channel = nil
            end
            return true
        end
    end
    return false
end

--- Wake the oldest waiting task in FIFO order.
-- @param reason any Optional wakeup reason stored in `task.wake_reason` (e.g. errno.EINTR).
-- @return table|nil task The woken task, or nil if the queue was empty.
function WaitQueue:wake_one(reason)
    if #self.waiters == 0 then
        return nil
    end
    local entry = table.remove(self.waiters, 1)
    local task = entry.task
    if task.wait_channel == self then
        task.wait_channel = nil
    end
    task.wake_reason = reason
    if entry.wake_cb then
        entry.wake_cb(task, reason)
    end
    return task
end

--- Wake all waiting tasks in FIFO order.
-- @param reason any Optional wakeup reason.
-- @return number count Number of tasks woken.
function WaitQueue:wake_all(reason)
    local woken = 0
    while #self.waiters > 0 do
        self:wake_one(reason)
        woken = woken + 1
    end
    return woken
end

--- Return number of tasks currently parked on this queue.
-- @return number
function WaitQueue:len()
    return #self.waiters
end

--- Return true iff no tasks are waiting on this queue.
-- @return boolean
function WaitQueue:is_empty()
    return #self.waiters == 0
end

--- Initialize module (no-op). @return boolean ok
function M.init()
    return true
end

--- Self-test: verify FIFO wakeup, remove, and wake_all.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local wq = M.new("selftest")
    local t1, t2, t3 = { id = 1 }, { id = 2 }, { id = 3 }
    wq:add(t1)
    wq:add(t2)
    wq:add(t3)
    wq:remove(t2)
    if wq:wake_one("ok") ~= t1 or t1.wake_reason ~= "ok" then
        return false, "FIFO wake_one failed"
    end
    if wq:wake_all("done") ~= 1 or not wq:is_empty() then
        return false, "wake_all failed"
    end
    return true
end

return M
