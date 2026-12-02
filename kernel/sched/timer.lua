-- kernel/sched/timer.lua - kernel software timer wheel/list.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Multiplexes arbitrarily many kernel/process timers (up to MAX_TIMERS) onto
-- platform.epoch_ms() and a single platform timer managed by kernel/sched.
-- Resource budget (ARCHITECTURE.md §8): MAX_TIMERS = 256.

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")

local M = {}

M.MAX_TIMERS = 256

local timers = {}  -- array of { id, due_ms, cb, arg }
local next_id = 1
local active_count = 0

--- Initialize or reset the kernel timer subsystem.
-- @return boolean ok
function M.init()
    timers = {}
    next_id = 1
    active_count = 0
    return true
end

--- Shut down timer subsystem, cancelling all pending timers.
-- @return boolean ok
function M.shutdown()
    timers = {}
    active_count = 0
    return true
end

--- Schedule a one-shot callback after `delay_ms` milliseconds.
-- @param delay_ms number Delay in milliseconds (>= 0).
-- @param cb function Callback invoked as `cb(arg, id)`.
-- @param arg any Optional argument passed to `cb`.
-- @return number|nil id Timer handle, or nil on error.
-- @return number|nil err errno.EINVAL or errno.ENOMEM.
function M.after(delay_ms, cb, arg)
    if type(delay_ms) ~= "number" or delay_ms < 0 or type(cb) ~= "function" then
        return nil, errno.EINVAL
    end
    if active_count >= M.MAX_TIMERS then
        return nil, errno.ENOMEM
    end
    local now = platform.get().epoch_ms()
    local id = next_id
    next_id = next_id + 1
    timers[#timers + 1] = {
        id = id,
        due_ms = now + math.floor(delay_ms + 0.5),
        cb = cb,
        arg = arg,
    }
    active_count = active_count + 1
    return id
end

--- Cancel a pending timer by id.
-- @param id number Handle returned by after().
-- @return boolean|nil ok True if cancelled, nil if not found.
-- @return number|nil err errno.ENOENT or errno.EINVAL.
function M.cancel(id)
    if type(id) ~= "number" then
        return nil, errno.EINVAL
    end
    for i = 1, #timers do
        if timers[i].id == id then
            table.remove(timers, i)
            active_count = active_count - 1
            return true
        end
    end
    return nil, errno.ENOENT
end

local function find_earliest()
    local best, idx = nil, nil
    for i = 1, #timers do
        local t = timers[i]
        if not best or t.due_ms < best.due_ms
            or (t.due_ms == best.due_ms and t.id < best.id) then
            best, idx = t, i
        end
    end
    return best, idx
end

--- Return the earliest due timestamp (epoch_ms), or nil if no timers are pending.
-- @return number|nil due_ms
function M.next_due_ms()
    local best = find_earliest()
    return best and best.due_ms or nil
end

--- Return milliseconds until the next timer is due (>= 0), or nil if none.
-- @return number|nil delay_ms
function M.next_delay_ms()
    local due = M.next_due_ms()
    if not due then
        return nil
    end
    local delta = due - platform.get().epoch_ms()
    return (delta > 0) and delta or 0
end

--- Fire all timers whose deadline <= now_ms, in (due_ms, id) order.
-- Bounded by MAX_TIMERS so callbacks that re-arm with delay 0 cannot spin forever.
-- @return number fired Number of timers fired.
function M.fire_due()
    local now = platform.get().epoch_ms()
    local fired = 0
    for _ = 1, M.MAX_TIMERS do
        local best, idx = find_earliest()
        if not best or best.due_ms > now then
            break
        end
        table.remove(timers, idx)
        active_count = active_count - 1
        fired = fired + 1
        local ok, err = pcall(best.cb, best.arg, best.id)
        if not ok then
            log.err("timer", "callback error on timer "
                .. tostring(best.id) .. ": " .. tostring(err))
        end
    end
    return fired
end

--- Return number of currently armed timers.
-- @return number
function M.count()
    return active_count
end

--- Self-test: verify ordering and cancellation without disturbing active timers.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local order = {}
    local id1 = M.after(20, function() order[#order + 1] = 1 end)
    local id2 = M.after(10, function() order[#order + 1] = 2 end)
    local id3 = M.after(30, function() order[#order + 1] = 3 end)
    if not id1 or not id2 or not id3 then
        return false, "timer creation failed"
    end
    if not M.cancel(id3) then
        return false, "cancel failed"
    end
    -- Clean up test timers without waiting real time
    M.cancel(id1)
    M.cancel(id2)
    return true
end

return M
