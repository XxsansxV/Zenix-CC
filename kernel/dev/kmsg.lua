-- kernel/dev/kmsg.lua - /dev/kmsg character device source backed by kernel/core/log.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Exposes the kernel log ring buffer as a stream of structured records:
--   "<level>,<seq>,<ts_ms>;<subsys>: <msg>\n"
-- Ready to be mounted into /dev/kmsg by devfs in M2-08 (ARCHITECTURE.md §9,
-- ROADMAP.md M1-10).

local errno = require("kernel.core.errno")
local util = require("kernel.core.util")
local log = require("kernel.core.log")

local M = {}

M.DEVICE_NAME = "kmsg"
M.MAX_WRITE_LEN = log.MAX_MSG_LEN

--- Format a single log entry in /dev/kmsg wire format.
-- @param entry table Log entry from kernel/core/log.lua.
-- @return string line
function M.format_record(entry)
    return string.format(
        "%d,%d,%d;%s: %s\n",
        entry.level, entry.seq, entry.ts_ms, entry.subsys, entry.msg
    )
end

--- Open a new independent cursor handle onto the /dev/kmsg ring buffer.
-- @return table handle { read(max_bytes), write(data), close() }
function M.open()
    local cursor = 0
    local pending = ""
    local closed = false
    local h = {}

    --- Non-blocking read of up to `max_bytes` from /dev/kmsg.
    -- @param max_bytes number|nil Maximum bytes (default 512).
    -- @return string|nil data
    -- @return number|nil err errno.EBADF, errno.EINVAL, or errno.EAGAIN.
    function h.read(max_bytes)
        if closed then
            return nil, errno.EBADF
        end
        local n = (max_bytes == nil) and 512 or max_bytes
        if not util.is_integer(n) or n < 1 then
            return nil, errno.EINVAL
        end
        if #pending == 0 then
            local entries = log.read(cursor, 1)
            if #entries == 0 then
                return nil, errno.EAGAIN
            end
            local e = entries[1]
            cursor = e.seq
            pending = M.format_record(e)
        end
        if #pending <= n then
            local out = pending
            pending = ""
            return out
        end
        local out = pending:sub(1, n)
        pending = pending:sub(n + 1)
        return out
    end

    --- Inject a message into the kernel log ring buffer via /dev/kmsg.
    -- @param data string
    -- @return number|nil written
    -- @return number|nil err errno.EBADF or errno.EINVAL.
    function h.write(data)
        if closed then
            return nil, errno.EBADF
        end
        if type(data) ~= "string" then
            return nil, errno.EINVAL
        end
        local text = data:gsub("[\r\n]+$", "")
        log.info("kmsg", text)
        return #data
    end

    --- Close this /dev/kmsg handle.
    -- @return boolean ok
    function h.close()
        closed = true
        pending = ""
        return true
    end

    return h
end

--- Return all currently buffered /dev/kmsg records concatenated as a string.
-- @return string dump
function M.read_all()
    local entries = log.read()
    local out = {}
    for i = 1, #entries do
        out[i] = M.format_record(entries[i])
    end
    return table.concat(out)
end

--- Initialize /dev/kmsg source (no-op; depends on kernel/core/log).
-- @return boolean ok
function M.init()
    return true
end

--- Self-test: verify record formatting and open/close lifecycle.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local rec = M.format_record({
        level = log.INFO, seq = 1, ts_ms = 100, subsys = "t", msg = "hi",
    })
    if rec ~= "6,1,100;t: hi\n" then
        return false, "format_record mismatch: " .. tostring(rec)
    end
    local h = M.open()
    h.close()
    local r, err = h.read(16)
    if r ~= nil or err ~= errno.EBADF then
        return false, "closed handle did not return EBADF"
    end
    return true
end

return M
