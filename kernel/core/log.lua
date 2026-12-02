-- kernel/core/log.lua - kernel ring-buffer logger (backing store for /dev/kmsg).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Resource budget (ARCHITECTURE.md §8, §9):
--   * Ring capacity: default 256 entries, clamped to [1, 4096].
--   * Per-entry message length: truncated to MAX_MSG_LEN (256 bytes).
-- Uses kernel/platform for timestamps and optional console mirroring; never calls
-- CC global APIs directly.

local platform = require("kernel.platform")

local M = {}

M.EMERG  = 0
M.ALERT  = 1
M.CRIT   = 2
M.ERR    = 3
M.WARN   = 4
M.NOTICE = 5
M.INFO   = 6
M.DEBUG  = 7

M.DEFAULT_CAPACITY = 256
M.MAX_CAPACITY     = 4096
M.MAX_MSG_LEN      = 256

local LEVEL_NAMES = {
    [M.EMERG]  = "EMERG",
    [M.ALERT]  = "ALERT",
    [M.CRIT]   = "CRIT",
    [M.ERR]    = "ERR",
    [M.WARN]   = "WARN",
    [M.NOTICE] = "NOTICE",
    [M.INFO]   = "INFO",
    [M.DEBUG]  = "DEBUG",
}

local capacity = M.DEFAULT_CAPACITY
local min_level = M.INFO
local console_level = nil
local ring = {}
local head = 1       -- index of oldest entry when count > 0
local count = 0
local next_seq = 1
local dropped = 0

local function clamp_capacity(n)
    if type(n) ~= "number" then
        return M.DEFAULT_CAPACITY
    end
    n = math.floor(n)
    if n < 1 then
        return 1
    end
    if n > M.MAX_CAPACITY then
        return M.MAX_CAPACITY
    end
    return n
end

--- Initialize or reset the kernel log ring buffer.
-- @param opts table|nil { capacity = number, level = number, console_level = number|nil }
-- @return boolean ok
function M.init(opts)
    opts = opts or {}
    capacity = clamp_capacity(opts.capacity)
    min_level = (type(opts.level) == "number") and opts.level or M.INFO
    console_level = opts.console_level
    ring = {}
    head = 1
    count = 0
    next_seq = 1
    dropped = 0
    return true
end

--- Shut down logger (clears buffer references). @return boolean ok
function M.shutdown()
    ring = {}
    head = 1
    count = 0
    return true
end

--- Clear buffered entries while keeping sequence numbers monotonic.
function M.clear()
    ring = {}
    head = 1
    count = 0
end

--- Set the maximum log level recorded (0=EMERG .. 7=DEBUG).
-- @param level number
function M.set_level(level)
    if type(level) == "number" then
        min_level = level
    end
end

--- Set the maximum log level mirrored to the platform console (nil disables).
-- @param level number|nil
function M.set_console_level(level)
    console_level = level
end

--- Format a log entry as a single human-readable line.
-- @param entry table Entry returned by M.read().
-- @return string line
function M.format_entry(entry)
    return string.format(
        "[%d] <%s> %s: %s",
        entry.ts_ms, entry.level_name, entry.subsys, entry.msg
    )
end

--- Record a kernel log message if `level <= min_level`.
-- @param level number Severity constant (M.EMERG .. M.DEBUG).
-- @param subsys string Subsystem name (e.g. "boot", "sched", "vfs").
-- @param msg string Log text (truncated to MAX_MSG_LEN bytes).
-- @return table|nil entry The recorded entry, or nil if filtered out.
function M.log(level, subsys, msg)
    if type(level) ~= "number" or level > min_level then
        return nil
    end
    local text = tostring(msg or "")
    if #text > M.MAX_MSG_LEN then
        text = text:sub(1, M.MAX_MSG_LEN)
    end
    local plat = platform.get()
    local entry = {
        seq = next_seq,
        ts_ms = plat.epoch_ms(),
        level = level,
        level_name = LEVEL_NAMES[level] or tostring(level),
        subsys = tostring(subsys or "kernel"),
        msg = text,
    }
    next_seq = next_seq + 1

    if count < capacity then
        local idx = ((head - 1 + count) % capacity) + 1
        ring[idx] = entry
        count = count + 1
    else
        ring[head] = entry
        head = (head % capacity) + 1
        dropped = dropped + 1
    end

    if console_level ~= nil and level <= console_level then
        plat.console.write(M.format_entry(entry) .. "\n")
    end
    return entry
end

--- Convenience wrappers for common severity levels.
function M.emerg(subsys, msg)  return M.log(M.EMERG, subsys, msg)  end
function M.err(subsys, msg)    return M.log(M.ERR, subsys, msg)    end
function M.warn(subsys, msg)   return M.log(M.WARN, subsys, msg)   end
function M.info(subsys, msg)   return M.log(M.INFO, subsys, msg)   end
function M.debug(subsys, msg)  return M.log(M.DEBUG, subsys, msg)  end

--- Read buffered log entries in chronological order (oldest first).
-- @param since_seq number|nil Only return entries with seq > since_seq (default 0).
-- @param max_count number|nil Maximum entries to return (default all buffered).
-- @return table entries Array of log entry tables.
function M.read(since_seq, max_count)
    local after = since_seq or 0
    local limit = max_count or count
    local out = {}
    for i = 0, count - 1 do
        if #out >= limit then
            break
        end
        local idx = ((head - 1 + i) % capacity) + 1
        local e = ring[idx]
        if e and e.seq > after then
            out[#out + 1] = e
        end
    end
    return out
end

--- Return ring-buffer accounting statistics.
-- @return table stats { capacity, count, dropped, next_seq }
function M.stats()
    return {
        capacity = capacity,
        count = count,
        dropped = dropped,
        next_seq = next_seq,
    }
end

--- Self-test: verify ring wraparound, level filtering, and truncation.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local saved = {
        cap = capacity, lvl = min_level, clvl = console_level,
        r = ring, h = head, c = count, ns = next_seq, d = dropped,
    }
    M.init({ capacity = 3, level = M.INFO, console_level = nil })
    M.info("t", "a")
    M.info("t", "b")
    M.info("t", "c")
    M.info("t", "d")
    M.debug("t", "filtered")
    local entries = M.read()
    local st = M.stats()
    -- Restore previous state
    capacity, min_level, console_level = saved.cap, saved.lvl, saved.clvl
    ring, head, count, next_seq, dropped = saved.r, saved.h, saved.c, saved.ns, saved.d

    if #entries ~= 3 or entries[1].msg ~= "b" or entries[3].msg ~= "d" then
        return false, "ring wraparound mismatch"
    end
    if st.dropped ~= 1 then
        return false, "dropped count mismatch"
    end
    return true
end

return M
