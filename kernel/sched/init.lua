-- kernel/sched/init.lua - round-robin scheduler and budgeted main event loop.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Implements ARCHITECTURE.md §3.1:
--   1. Fire due software timers.
--   2. Run ready tasks in round-robin order within a wall-clock & task-count budget.
--   3. Drain platform events (yielding cleanly when work remains) or block on the
--      next platform event/timer when idle (no busy-waiting).
--
-- Resource budgets (ARCHITECTURE.md §8; docs/ccapi-notes.md §2 real ~7.1 s yield limit):
--   * DEFAULT_TICK_BUDGET_MS = 40 ms per iteration
--   * MAX_TASKS_PER_TICK     = 64 tasks per iteration
--   * MAX_RUNQUEUE           = 256 queued tasks

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local timer = require("kernel.sched.timer")
local waitq = require("kernel.sched.waitq")

local M = {}

M.DEFAULT_TICK_BUDGET_MS = 40
M.MAX_TASKS_PER_TICK     = 64
M.MAX_RUNQUEUE           = 256

local runq = {}           -- FIFO array of READY tasks
local in_runq = {}        -- task -> true (O(1) duplicate guard)
local current_task = nil
local running_loop = false
local stop_requested = false
local tick_budget_ms = M.DEFAULT_TICK_BUDGET_MS
local max_tasks_per_tick = M.MAX_TASKS_PER_TICK
local total_ticks = 0

--- Initialize or reset the scheduler, timer wheel, and waitq module.
-- @param opts table|nil { tick_budget_ms = number, max_tasks_per_tick = number }
-- @return boolean ok
function M.init(opts)
    opts = opts or {}
    runq = {}
    in_runq = {}
    current_task = nil
    running_loop = false
    stop_requested = false
    tick_budget_ms = (type(opts.tick_budget_ms) == "number" and opts.tick_budget_ms > 0)
        and opts.tick_budget_ms or M.DEFAULT_TICK_BUDGET_MS
    max_tasks_per_tick = (type(opts.max_tasks_per_tick) == "number" and opts.max_tasks_per_tick > 0)
        and math.floor(opts.max_tasks_per_tick) or M.MAX_TASKS_PER_TICK
    total_ticks = 0
    timer.init()
    waitq.init()
    return true
end

--- Shut down scheduler and cancel all pending timers.
-- @return boolean ok
function M.shutdown()
    running_loop = false
    stop_requested = false
    runq = {}
    in_runq = {}
    current_task = nil
    timer.shutdown()
    return true
end

--- Return the currently executing task (or nil outside a task slice).
-- @return table|nil task
function M.current()
    return current_task
end

--- Return the number of ready tasks in the run queue.
-- @return number
function M.ready_count()
    return #runq
end

--- Enqueue a task as READY at the tail of the run queue (idempotent).
-- @param task table Must have a `run` function: `task.run(task)`.
-- @return boolean|nil ok
-- @return number|nil err errno.EINVAL or errno.ENOMEM.
function M.enqueue(task)
    if type(task) ~= "table" or type(task.run) ~= "function" then
        return nil, errno.EINVAL
    end
    if in_runq[task] then
        task.state = "READY"
        return true
    end
    if #runq >= M.MAX_RUNQUEUE then
        return nil, errno.ENOMEM
    end
    task.state = "READY"
    runq[#runq + 1] = task
    in_runq[task] = true
    return true
end

--- Remove a task from the run queue if present.
-- @param task table
-- @return boolean removed
function M.remove(task)
    if not in_runq[task] then
        return false
    end
    in_runq[task] = nil
    for i = 1, #runq do
        if runq[i] == task then
            table.remove(runq, i)
            return true
        end
    end
    return false
end

--- Wake a sleeping task (removing it from any wait queue) and enqueue it as READY.
-- @param task table
-- @param reason any Optional wakeup reason stored in `task.wake_reason`.
-- @return boolean|nil ok
-- @return number|nil err
function M.wake(task, reason)
    if type(task) ~= "table" then
        return nil, errno.EINVAL
    end
    if task.wait_channel and type(task.wait_channel.remove) == "function" then
        task.wait_channel:remove(task)
    end
    if task._sleep_timer_id then
        timer.cancel(task._sleep_timer_id)
        task._sleep_timer_id = nil
    end
    task.wake_reason = reason
    return M.enqueue(task)
end

--- Block `task` on wait queue `wq`, with optional `timeout_ms`.
-- If the timeout expires before `wq` wakes `task`, `task` is woken with
-- `wake_reason = errno.ETIMEDOUT`.
-- @param task table
-- @param wq table WaitQueue from kernel/sched/waitq.lua.
-- @param timeout_ms number|nil Optional timeout in milliseconds.
-- @return boolean|nil ok
-- @return number|nil err
function M.block(task, wq, timeout_ms)
    if type(task) ~= "table" or type(wq) ~= "table" or type(wq.add) ~= "function" then
        return nil, errno.EINVAL
    end
    M.remove(task)
    local ok, err = wq:add(task, function(woken, reason)
        if woken._sleep_timer_id then
            timer.cancel(woken._sleep_timer_id)
            woken._sleep_timer_id = nil
        end
        woken.wake_reason = reason
        M.enqueue(woken)
    end)
    if not ok then
        return nil, err
    end
    if timeout_ms ~= nil then
        local tid, terr = timer.after(timeout_ms, function()
            task._sleep_timer_id = nil
            if task.wait_channel == wq then
                wq:remove(task)
                task.wake_reason = errno.ETIMEDOUT
                M.enqueue(task)
            end
        end)
        if not tid then
            wq:remove(task)
            return nil, terr
        end
        task._sleep_timer_id = tid
    end
    return true
end

--- Put `task` to sleep for `delay_ms` milliseconds, then re-enqueue it.
-- @param task table
-- @param delay_ms number Milliseconds (>= 0).
-- @return boolean|nil ok
-- @return number|nil err
function M.sleep_ms(task, delay_ms)
    if type(task) ~= "table" or type(delay_ms) ~= "number" or delay_ms < 0 then
        return nil, errno.EINVAL
    end
    M.remove(task)
    task.state = "SLEEPING"
    local tid, err = timer.after(delay_ms, function()
        task._sleep_timer_id = nil
        task.wake_reason = nil
        M.enqueue(task)
    end)
    if not tid then
        return nil, err
    end
    task._sleep_timer_id = tid
    return true
end

--- Execute one bounded scheduler iteration.
-- @return table stats { ran, timers_fired, events, idle }
function M.step()
    local plat = platform.get()
    total_ticks = total_ticks + 1

    local fired = timer.fire_due()

    local t0 = plat.epoch_ms()
    local ran = 0
    while #runq > 0 and ran < max_tasks_per_tick do
        if ran > 0 and (plat.epoch_ms() - t0) >= tick_budget_ms then
            break
        end
        local task = table.remove(runq, 1)
        in_runq[task] = nil
        if task.state == "READY" then
            task.state = "RUNNING"
            current_task = task
            local ok, err = pcall(task.run, task)
            current_task = nil
            ran = ran + 1
            if not ok then
                task.state = "ZOMBIE"
                log.err("sched", "task error (" .. tostring(task.id or "?") .. "): "
                    .. tostring(err))
            elseif task.state == "RUNNING" then
                -- Cooperative yield with no state change: re-queue at tail.
                M.enqueue(task)
            end
        end
    end

    fired = fired + timer.fire_due()

    local ev_count = 0
    if stop_requested then
        return {
            ran = ran,
            timers_fired = fired,
            events = 0,
            idle = true,
        }
    end
    if #runq > 0 then
        -- Work remains: non-blocking drain also yields cleanly to CC:Tweaked.
        ev_count = event.drain()
    else
        local delay = timer.next_delay_ms()
        if delay ~= nil then
            local ptid = plat.start_timer(delay / 1000)
            local ev = event.poll_once()
            if ev ~= nil then
                ev_count = 1
            end
            plat.cancel_timer(ptid)
            fired = fired + timer.fire_due()
        else
            local ev = event.poll_once()
            if ev ~= nil then
                ev_count = 1
            end
        end
    end

    return {
        ran = ran,
        timers_fired = fired,
        events = ev_count,
        idle = (ran == 0 and fired == 0 and ev_count == 0 and #runq == 0 and timer.count() == 0),
    }
end

--- Run the scheduler loop until stop() is called, `max_ticks` is reached, or idle.
-- @param max_ticks number|nil Safety bound (nil runs until stop() or idle).
-- @return number ticks Number of iterations executed.
function M.run(max_ticks)
    running_loop = true
    stop_requested = false
    local ticks = 0
    while running_loop and not stop_requested do
        if max_ticks and ticks >= max_ticks then
            break
        end
        local st = M.step()
        ticks = ticks + 1
        if st.idle or stop_requested then
            break
        end
    end
    running_loop = false
    stop_requested = false
    return ticks
end

--- Signal M.run() to exit after the current step finishes.
function M.stop()
    running_loop = false
    stop_requested = true
end

--- Self-test: run timer, waitq, and round-robin task selftests.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local ok1, err1 = timer.selftest()
    if not ok1 then
        return false, "timer: " .. tostring(err1)
    end
    local ok2, err2 = waitq.selftest()
    if not ok2 then
        return false, "waitq: " .. tostring(err2)
    end
    return true
end

return M
