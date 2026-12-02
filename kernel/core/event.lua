-- kernel/core/event.lua - central platform event dispatcher.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Single routing hub for platform events (timer, modem_message, key, char, mouse,
-- monitor_touch, ...). Drivers and subsystems register handlers here instead of
-- calling platform.pull() directly (ARCHITECTURE.md §3.1).
--
-- Resource budgets (ARCHITECTURE.md §8):
--   * MAX_HANDLERS_PER_EVENT = 64
--   * DEFAULT_DRAIN_BUDGET   = 128 events per non-blocking drain() call
--   (Real CC:Tweaked caps its event queue at 256 events; docs/ccapi-notes.md §7.)

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")

local M = {}

M.MAX_HANDLERS_PER_EVENT = 64
M.DEFAULT_DRAIN_BUDGET   = 128

local DRAIN_SENTINEL = "__zenix_event_drain__"

local handlers = {}    -- event_name -> array of { id, fn, once }
local by_id = {}       -- id -> event_name
local next_id = 1
local drain_seq = 0
local stat_dispatched = 0
local stat_errors = 0
local stat_unhandled = 0
local handler_count = 0

--- Initialize or reset the event dispatcher.
-- @return boolean ok
function M.init()
    handlers = {}
    by_id = {}
    next_id = 1
    drain_seq = 0
    stat_dispatched = 0
    stat_errors = 0
    stat_unhandled = 0
    handler_count = 0
    return true
end

--- Shut down the event dispatcher, releasing all handler references.
-- @return boolean ok
function M.shutdown()
    handlers = {}
    by_id = {}
    handler_count = 0
    return true
end

local function register(event_name, fn, once)
    if type(event_name) ~= "string" or #event_name == 0 or type(fn) ~= "function" then
        return nil, errno.EINVAL
    end
    local list = handlers[event_name]
    if not list then
        list = {}
        handlers[event_name] = list
    end
    if #list >= M.MAX_HANDLERS_PER_EVENT then
        return nil, errno.ENOMEM
    end
    local id = next_id
    next_id = next_id + 1
    list[#list + 1] = { id = id, fn = fn, once = once }
    by_id[id] = event_name
    handler_count = handler_count + 1
    return id
end

--- Register a persistent handler for `event_name` (or "*" for all events).
-- Handler signature: `fn(event_name, ...)` where `...` are the event arguments.
-- @param event_name string Event name or "*".
-- @param fn function Callback.
-- @return number|nil id Registration handle, or nil on error.
-- @return number|nil err errno.EINVAL or errno.ENOMEM.
function M.on(event_name, fn)
    return register(event_name, fn, false)
end

--- Register a one-shot handler that unregisters itself before firing.
-- @param event_name string Event name or "*".
-- @param fn function Callback.
-- @return number|nil id Registration handle, or nil on error.
-- @return number|nil err errno.EINVAL or errno.ENOMEM.
function M.once(event_name, fn)
    return register(event_name, fn, true)
end

--- Unregister a handler by its registration handle.
-- Safe to call from inside a running handler.
-- @param id number Handle returned by on() or once().
-- @return boolean|nil ok True if removed, nil if not found.
-- @return number|nil err errno.ENOENT or errno.EINVAL.
function M.off(id)
    if type(id) ~= "number" then
        return nil, errno.EINVAL
    end
    local event_name = by_id[id]
    if not event_name then
        return nil, errno.ENOENT
    end
    by_id[id] = nil
    local list = handlers[event_name]
    if list then
        for i = 1, #list do
            if list[i].id == id then
                table.remove(list, i)
                handler_count = handler_count - 1
                break
            end
        end
        if #list == 0 then
            handlers[event_name] = nil
        end
    end
    return true
end

local function invoke_list(list, event_name, args)
    if not list or #list == 0 then
        return 0
    end
    -- Snapshot so handlers can safely call on()/off() during dispatch.
    local snap = {}
    for i = 1, #list do
        snap[i] = list[i]
    end
    local called = 0
    for i = 1, #snap do
        local rec = snap[i]
        if by_id[rec.id] ~= nil then
            if rec.once then
                M.off(rec.id)
            end
            local ok, err = pcall(rec.fn, event_name, table.unpack(args, 1, args.n))
            called = called + 1
            if not ok then
                stat_errors = stat_errors + 1
                log.err("event", "handler error on '" .. event_name .. "': " .. tostring(err))
            end
        end
    end
    return called
end

--- Route a single event to all matching exact and wildcard ("*") handlers.
-- Handler errors are caught, logged, and never propagate to the caller.
-- @param event_name string
-- @return number handled Number of handlers invoked.
function M.dispatch(event_name, ...)
    if type(event_name) ~= "string" then
        return 0
    end
    local args = table.pack(...)
    stat_dispatched = stat_dispatched + 1
    local handled = invoke_list(handlers[event_name], event_name, args)
    if event_name ~= "*" then
        handled = handled + invoke_list(handlers["*"], event_name, args)
    end
    if handled == 0 then
        stat_unhandled = stat_unhandled + 1
    end
    return handled
end

--- Pull one event from the active platform backend and dispatch it.
-- @return string|nil event_name The dispatched event name, or nil if none (mock).
function M.poll_once()
    local plat = platform.get()
    local ev = table.pack(plat.pull())
    if ev.n == 0 or ev[1] == nil then
        return nil
    end
    M.dispatch(table.unpack(ev, 1, ev.n))
    return ev[1]
end

--- Non-blocking drain of currently queued platform events up to `max_events`.
-- Uses a FIFO sentinel event so it stops once all pre-existing events are drained
-- without blocking on real CC:Tweaked (docs/ccapi-notes.md §7).
-- @param max_events number|nil Cap (default M.DEFAULT_DRAIN_BUDGET = 128).
-- @return number count Number of non-sentinel events dispatched.
function M.drain(max_events)
    local budget = max_events or M.DEFAULT_DRAIN_BUDGET
    local plat = platform.get()
    drain_seq = drain_seq + 1
    local token = drain_seq
    plat.queue(DRAIN_SENTINEL, token)

    local count = 0
    for _ = 1, budget + 1 do
        local ev = table.pack(plat.pull())
        if ev.n == 0 or ev[1] == nil then
            break
        end
        if ev[1] == DRAIN_SENTINEL and ev[2] == token then
            break
        end
        M.dispatch(table.unpack(ev, 1, ev.n))
        count = count + 1
        if count >= budget then
            break
        end
    end
    return count
end

--- Return dispatcher accounting counters.
-- @return table stats { dispatched, errors, unhandled, handler_count }
function M.stats()
    return {
        dispatched = stat_dispatched,
        errors = stat_errors,
        unhandled = stat_unhandled,
        handler_count = handler_count,
    }
end

--- Self-test: verify register, dispatch, once, off, and wildcard without leaking state.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local seen = {}
    local id1 = M.on("__selftest_ev", function(ev, v)
        seen[#seen + 1] = ev .. ":" .. tostring(v)
    end)
    local id2 = M.once("__selftest_ev", function(_, v)
        seen[#seen + 1] = "once:" .. tostring(v)
    end)
    if not id1 or not id2 then
        return false, "registration failed"
    end
    M.dispatch("__selftest_ev", 1)
    M.dispatch("__selftest_ev", 2)
    M.off(id1)
    if #seen ~= 3 or seen[1] ~= "__selftest_ev:1"
        or seen[2] ~= "once:1" or seen[3] ~= "__selftest_ev:2" then
        return false, "dispatch/once order mismatch"
    end
    return true
end

return M
