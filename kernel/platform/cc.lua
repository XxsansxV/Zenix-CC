-- kernel/platform/cc.lua - real CC:Tweaked / CraftOS-PC platform backend.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- The ONLY kernel module (with mock.lua) allowed to call CC globals.
-- Interface and error conventions: docs/decisions/0002-platform-shim-interface.md.
-- Budget: every function is O(path depth) or a single CC call; no loops over
-- unbounded input (directory listing is bounded by the listing size).

local M = {}

local function split_path(path)
    local combined = fs.combine(path, "")
    local parts = {}
    for part in combined:gmatch("[^/]+") do
        parts[#parts + 1] = part
    end
    return parts
end

-- Returns the ENOTDIR reason if any proper ancestor of `path` is a regular file.
local function ancestor_error(path)
    local parts = split_path(path)
    local prefix = ""
    for i = 1, #parts - 1 do
        prefix = prefix .. "/" .. parts[i]
        if fs.exists(prefix) and not fs.isDir(prefix) then
            return "ENOTDIR"
        end
    end
    return nil
end

local function parent_of(path)
    return fs.getDir(fs.combine(path, ""))
end

local function is_root(path)
    return fs.combine(path, "") == ""
end

local function map_message(msg)
    msg = tostring(msg)
    if msg:find("Access denied", 1, true) or msg:find("Read%-only") then
        return "EACCES"
    end
    if msg:find("Out of space", 1, true) or msg:find("space", 1, true) then
        return "ENOSPC"
    end
    return "EIO"
end

M.fs = {}

--- Test whether a path exists. @param path string @return boolean
function M.fs.exists(path)
    return fs.exists(path)
end

--- Test whether a path is a directory. @param path string @return boolean
function M.fs.is_dir(path)
    return fs.isDir(path)
end

--- List a directory (sorted names).
-- @param path string
-- @return table|nil names
-- @return string|nil reason ENOENT, ENOTDIR
function M.fs.list(path)
    if not fs.exists(path) then
        return nil, "ENOENT"
    end
    if not fs.isDir(path) then
        return nil, "ENOTDIR"
    end
    local names = fs.list(path)
    table.sort(names)
    return names
end

--- File size in bytes (0 for directories).
-- @return number|nil size
-- @return string|nil reason ENOENT
function M.fs.size(path)
    if not fs.exists(path) then
        return nil, "ENOENT"
    end
    return fs.getSize(path)
end

--- Create a directory and parents (idempotent).
-- @return boolean|nil ok
-- @return string|nil reason EEXIST, ENOTDIR, EACCES, EIO
function M.fs.make_dir(path)
    local err = ancestor_error(path)
    if err then
        return nil, err
    end
    if fs.exists(path) and not fs.isDir(path) then
        return nil, "EEXIST"
    end
    local ok, e = pcall(fs.makeDir, path)
    if not ok then
        return nil, map_message(e)
    end
    return true
end

--- Delete a path recursively; a missing path succeeds.
-- @return boolean|nil ok
-- @return string|nil reason EBUSY, EACCES, EIO
function M.fs.delete(path)
    if is_root(path) then
        return nil, "EBUSY"
    end
    local ok, e = pcall(fs.delete, path)
    if not ok then
        return nil, map_message(e)
    end
    return true
end

local function transfer(op, src, dst)
    if not fs.exists(src) then
        return nil, "ENOENT"
    end
    local err = ancestor_error(dst)
    if err then
        return nil, err
    end
    if fs.exists(dst) then
        return nil, "EEXIST"
    end
    local parent = parent_of(dst)
    if not fs.isDir(parent) then
        return nil, "ENOENT"
    end
    local src_c, dst_c = fs.combine(src, ""), fs.combine(dst, "")
    if dst_c:sub(1, #src_c + 1) == src_c .. "/" then
        return nil, "EINVAL"
    end
    local ok, e = pcall(op, src, dst)
    if not ok then
        return nil, map_message(e)
    end
    return true
end

--- Move a file or directory. @return boolean|nil ok @return string|nil reason
function M.fs.move(src, dst)
    return transfer(fs.move, src, dst)
end

--- Copy a file or directory. @return boolean|nil ok @return string|nil reason
function M.fs.copy(src, dst)
    return transfer(fs.copy, src, dst)
end

--- Free space on the root filesystem in bytes. @return number
function M.fs.free_space()
    return fs.getFreeSpace("/")
end

--- Capacity of the root filesystem in bytes. @return number|nil
function M.fs.capacity()
    return fs.getCapacity("/")
end

--- Open a file (binary).
-- @param path string
-- @param mode string "r", "w" or "a"
-- @return table|nil handle
-- @return string|nil reason ENOENT, EISDIR, ENOTDIR, EACCES, EINVAL, EIO
function M.fs.open(path, mode)
    if mode ~= "r" and mode ~= "w" and mode ~= "a" then
        return nil, "EINVAL"
    end
    local err = ancestor_error(path)
    if err then
        return nil, err
    end
    if mode == "r" then
        if not fs.exists(path) then
            return nil, "ENOENT"
        end
    elseif is_root(path) then
        return nil, "EISDIR"
    end
    if fs.exists(path) and fs.isDir(path) then
        return nil, "EISDIR"
    end
    local ok, raw, msg = pcall(fs.open, path, mode .. "b")
    if not ok then
        return nil, map_message(raw)
    end
    if not raw then
        return nil, map_message(msg)
    end
    local closed = false
    local h = {}
    function h.read(n)
        if closed or mode ~= "r" then
            return nil, "EBADF"
        end
        if type(n) ~= "number" or n < 1 then
            return nil, "EINVAL"
        end
        return raw.read(n)
    end
    function h.read_all()
        if closed or mode ~= "r" then
            return nil, "EBADF"
        end
        return raw.readAll() or ""
    end
    function h.write(s)
        if closed or mode == "r" then
            return nil, "EBADF"
        end
        raw.write(s)
        return true
    end
    function h.seek(whence, offset)
        if closed then
            return nil, "EBADF"
        end
        return raw.seek(whence or "cur", offset or 0)
    end
    function h.flush()
        if closed then
            return nil, "EBADF"
        end
        if raw.flush then
            raw.flush()
        end
        return true
    end
    function h.close()
        if not closed then
            closed = true
            raw.close()
        end
        return true
    end
    return h
end

--- Monotonic seconds. @return number
function M.clock()
    return os.clock()
end

--- Wall clock in integer milliseconds (UTC). @return number
function M.epoch_ms()
    return os.epoch("utc")
end

--- Start a timer. @param seconds number @return number id
function M.start_timer(seconds)
    return os.startTimer(seconds)
end

--- Cancel a timer by id. @param id number
function M.cancel_timer(id)
    os.cancelTimer(id)
end

--- Block until the next event. @return string name, ... event arguments
function M.pull()
    return os.pullEventRaw()
end

--- Queue an event. @param name string
function M.queue(name, ...)
    os.queueEvent(name, ...)
end

M.console = {}

--- Write text at the cursor, handling '\n' newlines with scrolling.
-- @param text string
function M.console.write(text)
    local s = tostring(text)
    local _, h = term.getSize()
    local pos = 1
    while pos <= #s do
        local nl = s:find("\n", pos, true)
        if nl then
            if nl > pos then
                term.write(s:sub(pos, nl - 1))
            end
            local _, y = term.getCursorPos()
            if y >= h then
                term.scroll(1)
                term.setCursorPos(1, h)
            else
                term.setCursorPos(1, y + 1)
            end
            pos = nl + 1
        else
            term.write(s:sub(pos))
            break
        end
    end
end

--- Terminal size. @return number width, number height
function M.console.size()
    return term.getSize()
end

--- Clear the terminal and home the cursor.
function M.console.clear()
    term.clear()
    term.setCursorPos(1, 1)
end

M.modem = {}

local MAX_CHANNEL = 65535

local function valid_channel(ch)
    return type(ch) == "number" and ch >= 0 and ch <= MAX_CHANNEL and ch % 1 == 0
end

local function wrap_modem(name)
    local raw = peripheral.wrap(name)
    local m = { name = name }
    function m.is_wireless()
        return raw.isWireless()
    end
    function m.open(ch)
        if not valid_channel(ch) then
            return nil, "EINVAL"
        end
        local ok = pcall(raw.open, ch)
        if not ok then
            return nil, "EMFILE"
        end
        return true
    end
    function m.close(ch)
        if not valid_channel(ch) then
            return nil, "EINVAL"
        end
        raw.close(ch)
        return true
    end
    function m.is_open(ch)
        return raw.isOpen(ch)
    end
    function m.close_all()
        raw.closeAll()
        return true
    end
    function m.transmit(ch, reply, payload)
        if not valid_channel(ch) or not valid_channel(reply) then
            return nil, "EINVAL"
        end
        local ok = pcall(raw.transmit, ch, reply, payload)
        if not ok then
            return nil, "EINVAL"
        end
        return true
    end
    return m
end

--- Names of attached modems. @return table names
function M.modem.list()
    local names = {}
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "modem" then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    return names
end

--- Get a modem object by name. @param name string @return table|nil modem
function M.modem.get(name)
    if peripheral.getType(name) ~= "modem" then
        return nil
    end
    return wrap_modem(name)
end

--- Platform identity and capability metadata (added in M1-02; keys added in M1-08).
-- @return table info { host, lua_version, is_color, has_bit32, keys }
function M.info()
    return {
        host = tostring(_HOST or "unknown"),
        lua_version = tostring(_VERSION or "unknown"),
        is_color = term.isColor(),
        has_bit32 = type(bit32) == "table",
        keys = {
            enter = keys and keys.enter or 257,
            backspace = keys and keys.backspace or 259,
        },
    }
end

--- Initialize the backend (nothing to do). @return boolean ok
function M.init()
    return true
end

--- Self-test: every interface entry exists with the right type.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local fns = {
        "clock", "epoch_ms", "start_timer", "cancel_timer", "pull", "queue", "info",
    }
    for _, k in ipairs(fns) do
        if type(M[k]) ~= "function" then
            return false, "missing " .. k
        end
    end
    for _, k in ipairs({ "exists", "is_dir", "list", "size", "open", "make_dir",
        "delete", "move", "copy", "free_space", "capacity" }) do
        if type(M.fs[k]) ~= "function" then
            return false, "missing fs." .. k
        end
    end
    return true
end

return M
