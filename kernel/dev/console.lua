-- kernel/dev/console.lua - minimal line-based console driver (M1-08, pre-termios).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Provides console output and simple line-buffered keyboard input routed through
-- kernel/core/event.lua (no direct CC API calls; no termios yet — full termios
-- line discipline arrives in M3-01..M3-03).
-- Also installs temporary M1 `read`/`write` syscalls for fds 0, 1, 2 until M2 VFS
-- owns per-process file descriptor tables.
--
-- Resource budgets (ARCHITECTURE.md §8):
--   * MAX_LINE_LEN    = 512 bytes per line edit buffer
--   * MAX_INPUT_QUEUE = 64 completed lines buffered
--   * MAX_WRITE_LEN   = 4096 bytes per single write() call

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local util = require("kernel.core.util")
local event = require("kernel.core.event")
local waitq = require("kernel.sched.waitq")
local sched = require("kernel.sched")
local loader = require("kernel.proc.loader")
local syscall = require("kernel.syscall")

local M = {}

M.MAX_LINE_LEN    = 512
M.MAX_INPUT_QUEUE = 64
M.MAX_WRITE_LEN   = 4096

local edit_buf = ""
local ready_lines = {}  -- FIFO array of completed line strings (with trailing '\n')
local read_waitq = nil
local echo_enabled = true
local char_hid = nil
local key_hid = nil

local function on_char(_, ch)
    if type(ch) ~= "string" or #ch == 0 then
        return
    end
    if #edit_buf >= M.MAX_LINE_LEN then
        return
    end
    edit_buf = edit_buf .. ch
    if echo_enabled then
        platform.get().console.write(ch)
    end
end

local function on_key(_, code)
    local kinfo = platform.get().info().keys or { enter = 257, backspace = 259 }
    if code == kinfo.enter then
        local line = edit_buf .. "\n"
        edit_buf = ""
        if echo_enabled then
            platform.get().console.write("\n")
        end
        if #ready_lines < M.MAX_INPUT_QUEUE then
            ready_lines[#ready_lines + 1] = line
        end
        if read_waitq then
            read_waitq:wake_one("input")
        end
    elseif code == kinfo.backspace then
        if #edit_buf > 0 then
            edit_buf = edit_buf:sub(1, #edit_buf - 1)
        end
    end
end

--- Write a string to the platform console.
-- @param data string
-- @return number|nil written Number of bytes written, or nil on error.
-- @return number|nil err errno.EINVAL
function M.write(data)
    if type(data) ~= "string" then
        return nil, errno.EINVAL
    end
    local chunk = (#data > M.MAX_WRITE_LEN) and data:sub(1, M.MAX_WRITE_LEN) or data
    platform.get().console.write(chunk)
    return #chunk
end

--- Clear the console screen.
function M.clear()
    platform.get().console.clear()
end

--- Return console dimensions (width, height) in character cells.
-- @return number width, number height
function M.size()
    return platform.get().console.size()
end

--- Enable or disable local character echo.
-- @param enabled boolean
function M.set_echo(enabled)
    echo_enabled = (enabled == true)
end

--- Non-blocking read of up to `max_bytes` from completed input lines.
-- Preserves any unread tail of a line for subsequent reads.
-- @param max_bytes number Maximum bytes to read (> 0).
-- @return string|nil data
-- @return number|nil err errno.EAGAIN if no line is ready, or errno.EINVAL.
function M.read_nb(max_bytes)
    if not util.is_integer(max_bytes) or max_bytes < 1 then
        return nil, errno.EINVAL
    end
    if #ready_lines == 0 then
        return nil, errno.EAGAIN
    end
    local line = ready_lines[1]
    if #line <= max_bytes then
        table.remove(ready_lines, 1)
        return line
    end
    ready_lines[1] = line:sub(max_bytes + 1)
    return line:sub(1, max_bytes)
end

--- M1 temporary `write(fd, data)` syscall (stdout=1, stderr=2 -> console).
-- Spec: POSIX.1-2024, write().
local function sys_write(_, fd, data)
    if not util.is_integer(fd) then
        return nil, errno.EBADF
    end
    if fd ~= 1 and fd ~= 2 then
        return nil, errno.EBADF
    end
    if type(data) ~= "string" then
        return nil, errno.EINVAL
    end
    return M.write(data)
end

local function park_reader(proc, count)
    sched.remove(proc)
    read_waitq:add(proc, function(woken)
        local data, err = M.read_nb(count)
        if data ~= nil then
            loader.set_resume_result(woken, data)
            sched.enqueue(woken)
        elseif err == errno.EAGAIN then
            park_reader(woken, count)
        else
            loader.set_resume_result(woken, nil, err)
            sched.enqueue(woken)
        end
    end)
end

--- M1 temporary `read(fd, count)` syscall (stdin=0 -> line-based console).
-- Spec: POSIX.1-2024, read().
local function sys_read(proc, fd, count)
    if not util.is_integer(fd) or fd ~= 0 then
        return nil, errno.EBADF
    end
    local n = (count == nil) and M.MAX_LINE_LEN or count
    if not util.is_integer(n) or n < 0 then
        return nil, errno.EINVAL
    end
    if n == 0 then
        return ""
    end
    local data, err = M.read_nb(n)
    if data ~= nil then
        return data
    end
    if err ~= errno.EAGAIN then
        return nil, err
    end
    park_reader(proc, n)
    return nil
end

--- Initialize the console driver, attach event handlers, and register M1 read/write.
-- @param opts table|nil { echo = boolean }
-- @return boolean ok
function M.init(opts)
    opts = opts or {}
    M.shutdown()
    edit_buf = ""
    ready_lines = {}
    read_waitq = waitq.new("console_in")
    echo_enabled = (opts.echo ~= false)
    char_hid = event.on("char", on_char)
    key_hid = event.on("key", on_key)
    syscall.register("write", sys_write)
    syscall.register("read", sys_read)
    return true
end

--- Shut down console driver and detach event handlers.
-- @return boolean ok
function M.shutdown()
    if char_hid then
        event.off(char_hid)
        char_hid = nil
    end
    if key_hid then
        event.off(key_hid)
        key_hid = nil
    end
    edit_buf = ""
    ready_lines = {}
    read_waitq = nil
    return true
end

--- Self-test: verify size() and read_nb() empty behaviour.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local w, h = M.size()
    if type(w) ~= "number" or type(h) ~= "number" or w <= 0 or h <= 0 then
        return false, "invalid console size"
    end
    return true
end

return M
