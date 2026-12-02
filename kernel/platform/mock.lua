-- kernel/platform/mock.lua - deterministic mock platform (virtual time, fs, modems).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- `mock.new(opts)` returns a backend implementing docs/decisions/0002-platform-shim-interface.md
-- plus test controls under `.mock`. Nothing here touches CC globals or real time.
--
-- opts: epoch_ms (default 1700000000000), capacity (bytes, default 1000000),
--       width/height (console, default 51x19), max_channels (default 128).
-- Budgets: all operations are bounded by the size of the virtual data they touch.

local M = {}

local MAX_CHANNEL = 65535

----------------------------------------------------------------------------
-- Virtual filesystem
----------------------------------------------------------------------------

local function split(path)
    local parts = {}
    for part in tostring(path):gmatch("[^/]+") do
        if part == ".." then
            parts[#parts] = nil
        elseif part ~= "." then
            parts[#parts + 1] = part
        end
    end
    return parts
end

local function new_dir()
    return { kind = "dir", children = {} }
end

local function clone_node(node)
    if node.kind == "file" then
        return { kind = "file", data = node.data }
    end
    local d = new_dir()
    for name, child in pairs(node.children) do
        d.children[name] = clone_node(child)
    end
    return d
end

local function tree_size(node)
    if node.kind == "file" then
        return #node.data
    end
    local total = 0
    for _, child in pairs(node.children) do
        total = total + tree_size(child)
    end
    return total
end

local function make_fs(capacity)
    local root = new_dir()
    local used = 0
    local f = {}

    local function walk(parts, upto)
        local node = root
        for i = 1, upto or #parts do
            if node.kind ~= "dir" then
                return nil, "ENOTDIR"
            end
            node = node.children[parts[i]]
            if not node then
                return nil, "ENOENT"
            end
        end
        return node
    end

    -- Resolve (and optionally create) the parent directory of parts.
    local function parent(parts, create)
        local node = root
        for i = 1, #parts - 1 do
            local child = node.children[parts[i]]
            if not child then
                if not create then
                    return nil, "ENOENT"
                end
                child = new_dir()
                node.children[parts[i]] = child
            elseif child.kind ~= "dir" then
                return nil, "ENOTDIR"
            end
            node = child
        end
        return node
    end

    function f.exists(path)
        return walk(split(path)) ~= nil
    end

    function f.is_dir(path)
        local node = walk(split(path))
        return node ~= nil and node.kind == "dir"
    end

    function f.list(path)
        local node, err = walk(split(path))
        if not node then
            return nil, err
        end
        if node.kind ~= "dir" then
            return nil, "ENOTDIR"
        end
        local names = {}
        for name in pairs(node.children) do
            names[#names + 1] = name
        end
        table.sort(names)
        return names
    end

    function f.size(path)
        local node, err = walk(split(path))
        if not node then
            return nil, err
        end
        if node.kind == "dir" then
            return 0
        end
        return #node.data
    end

    function f.make_dir(path)
        local parts = split(path)
        if #parts == 0 then
            return true
        end
        local dir, err = parent(parts, true)
        if not dir then
            return nil, err
        end
        local existing = dir.children[parts[#parts]]
        if existing then
            if existing.kind == "dir" then
                return true
            end
            return nil, "EEXIST"
        end
        dir.children[parts[#parts]] = new_dir()
        return true
    end

    function f.delete(path)
        local parts = split(path)
        if #parts == 0 then
            return nil, "EBUSY"
        end
        local dir = parent(parts, false)
        if not dir then
            return true
        end
        local node = dir.children[parts[#parts]]
        if node then
            used = used - tree_size(node)
            dir.children[parts[#parts]] = nil
        end
        return true
    end

    local function transfer(src, dst, is_move)
        local sp, dp = split(src), split(dst)
        local node, err = walk(sp)
        if not node then
            return nil, err
        end
        local ddir, derr = parent(dp, false)
        if not ddir then
            return nil, derr
        end
        if #dp == 0 or ddir.children[dp[#dp]] then
            return nil, "EEXIST"
        end
        if #sp == 0 or (#dp > #sp and table.concat(dp, "/", 1, #sp) == table.concat(sp, "/")) then
            return nil, "EINVAL"
        end
        if is_move then
            local sdir = parent(sp, false)
            sdir.children[sp[#sp]] = nil
            ddir.children[dp[#dp]] = node
            return true
        end
        local size = tree_size(node)
        if used + size > capacity then
            return nil, "ENOSPC"
        end
        used = used + size
        ddir.children[dp[#dp]] = clone_node(node)
        return true
    end

    function f.move(src, dst)
        return transfer(src, dst, true)
    end

    function f.copy(src, dst)
        return transfer(src, dst, false)
    end

    function f.free_space()
        return capacity - used
    end

    function f.capacity()
        return capacity
    end

    function f.open(path, mode)
        if mode ~= "r" and mode ~= "w" and mode ~= "a" then
            return nil, "EINVAL"
        end
        local parts = split(path)
        local node
        if mode == "r" then
            local err
            node, err = walk(parts)
            if not node then
                return nil, err
            end
        else
            if #parts == 0 then
                return nil, "EISDIR"
            end
            local dir, err = parent(parts, true)
            if not dir then
                return nil, err
            end
            node = dir.children[parts[#parts]]
            if not node then
                node = { kind = "file", data = "" }
                dir.children[parts[#parts]] = node
            elseif mode == "w" and node.kind == "file" then
                used = used - #node.data
                node.data = ""
            end
        end
        if node.kind == "dir" then
            return nil, "EISDIR"
        end
        local pos = (mode == "a") and #node.data or 0
        local closed = false
        local h = {}
        function h.read(n)
            if closed or mode ~= "r" then
                return nil, "EBADF"
            end
            if type(n) ~= "number" or n < 1 then
                return nil, "EINVAL"
            end
            if pos >= #node.data then
                return nil
            end
            local s = node.data:sub(pos + 1, pos + n)
            pos = pos + #s
            return s
        end
        function h.read_all()
            if closed or mode ~= "r" then
                return nil, "EBADF"
            end
            local s = node.data:sub(pos + 1)
            pos = #node.data
            return s
        end
        function h.write(s)
            if closed or mode == "r" then
                return nil, "EBADF"
            end
            s = tostring(s)
            local at = (mode == "a") and #node.data or pos
            local new_len = math.max(#node.data, at + #s)
            local delta = new_len - #node.data
            if used + delta > capacity then
                return nil, "ENOSPC"
            end
            local data = node.data
            if at > #data then
                data = data .. string.rep("\0", at - #data)
            end
            node.data = data:sub(1, at) .. s .. data:sub(at + #s + 1)
            used = used + delta
            pos = at + #s
            return true
        end
        function h.seek(whence, offset)
            if closed then
                return nil, "EBADF"
            end
            whence = whence or "cur"
            offset = offset or 0
            local base
            if whence == "set" then
                base = 0
            elseif whence == "cur" then
                base = pos
            elseif whence == "end" then
                base = #node.data
            else
                return nil, "EINVAL"
            end
            if base + offset < 0 then
                return nil, "EINVAL"
            end
            pos = base + offset
            return pos
        end
        function h.flush()
            if closed then
                return nil, "EBADF"
            end
            return true
        end
        function h.close()
            closed = true
            return true
        end
        return h
    end

    return f
end

----------------------------------------------------------------------------
-- Virtual network
----------------------------------------------------------------------------

--- Create a virtual network medium shared by modems of several mock platforms.
-- Wired modems on a network see each other; wireless modems see each other
-- within the sender's range. `net.drop` may be set to function(from, to, ch, msg)
-- returning true to drop a delivery (loss injection).
-- @return table net
function M.new_network()
    return { modems = {}, drop = nil }
end

local function deep_copy(v, seen)
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" or t == "nil" then
        return v, true
    end
    if t ~= "table" then
        return nil, false
    end
    seen = seen or {}
    if seen[v] then
        return seen[v], true
    end
    local out = {}
    seen[v] = out
    for k, val in pairs(v) do
        local ck, ok1 = deep_copy(k, seen)
        local cv, ok2 = deep_copy(val, seen)
        if not ok1 or not ok2 then
            return nil, false
        end
        out[ck] = cv
    end
    return out, true
end

local function distance(a, b)
    local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function valid_channel(ch)
    return type(ch) == "number" and ch >= 0 and ch <= MAX_CHANNEL and ch % 1 == 0
end

----------------------------------------------------------------------------
-- Platform instance
----------------------------------------------------------------------------

--- Create a mock platform backend.
-- @param opts table|nil See file header.
-- @return table backend
function M.new(opts)
    opts = opts or {}
    local P = {}
    local now_ms = 0
    local epoch0 = opts.epoch_ms or 1700000000000
    local next_timer = 1
    local timers = {}
    local events = {}
    local max_channels = opts.max_channels or 128
    local console_buf = {}
    local modems = {}

    P.mock = {}

    function P.clock()
        return now_ms / 1000
    end

    function P.epoch_ms()
        return epoch0 + now_ms
    end

    function P.start_timer(seconds)
        local id = next_timer
        next_timer = next_timer + 1
        local delay = math.floor((tonumber(seconds) or 0) * 1000 + 0.5)
        if delay < 0 then
            delay = 0
        end
        timers[#timers + 1] = { id = id, due = now_ms + delay }
        return id
    end

    function P.cancel_timer(id)
        for i, t in ipairs(timers) do
            if t.id == id then
                table.remove(timers, i)
                return
            end
        end
    end

    local function earliest()
        local best, bi
        for i, t in ipairs(timers) do
            if not best or t.due < best.due or (t.due == best.due and t.id < best.id) then
                best, bi = t, i
            end
        end
        return best, bi
    end

    function P.queue(name, ...)
        events[#events + 1] = table.pack(name, ...)
    end

    function P.pull()
        if #events == 0 then
            local t, i = earliest()
            if not t then
                return nil
            end
            table.remove(timers, i)
            if t.due > now_ms then
                now_ms = t.due
            end
            return "timer", t.id
        end
        local ev = table.remove(events, 1)
        return table.unpack(ev, 1, ev.n)
    end

    --- Advance virtual time, queueing "timer" events in order.
    -- @param ms number Milliseconds to advance (>= 0).
    function P.mock.advance(ms)
        local target = now_ms + ms
        while true do
            local t, i = earliest()
            if not t or t.due > target then
                break
            end
            table.remove(timers, i)
            if t.due > now_ms then
                now_ms = t.due
            end
            P.queue("timer", t.id)
        end
        now_ms = target
    end

    -- Filesystem
    P.fs = make_fs(opts.capacity or 1000000)

    -- Console
    P.console = {}
    local width, height = opts.width or 51, opts.height or 19

    function P.console.write(text)
        console_buf[#console_buf + 1] = tostring(text)
    end

    function P.console.size()
        return width, height
    end

    function P.console.clear()
        console_buf = {}
    end

    --- Everything written to the console since the last clear.
    -- @return string
    function P.mock.console_text()
        return table.concat(console_buf)
    end

    -- Modems
    P.modem = {}

    function P.modem.list()
        local names = {}
        for name in pairs(modems) do
            names[#names + 1] = name
        end
        table.sort(names)
        return names
    end

    function P.modem.get(name)
        local rec = modems[name]
        return rec and rec.api or nil
    end

    --- Attach a virtual modem to this platform.
    -- @param name string Peripheral name (e.g. "top").
    -- @param mopts table { net = network, wireless = bool, pos = {x,y,z}, range = number }
    -- @return table modem The modem object (same as platform.modem.get(name)).
    function P.mock.add_modem(name, mopts)
        local net = assert(mopts and mopts.net, "net required")
        local rec = {
            name = name,
            net = net,
            wireless = mopts.wireless and true or false,
            pos = mopts.pos or { x = 0, y = 0, z = 0 },
            range = mopts.range or 64,
            open = {},
            count = 0,
            owner = P,
        }
        local api = { name = name }
        rec.api = api
        function api.is_wireless()
            return rec.wireless
        end
        function api.open(ch)
            if not valid_channel(ch) then
                return nil, "EINVAL"
            end
            if rec.open[ch] then
                return true
            end
            if rec.count >= max_channels then
                return nil, "EMFILE"
            end
            rec.open[ch] = true
            rec.count = rec.count + 1
            return true
        end
        function api.close(ch)
            if not valid_channel(ch) then
                return nil, "EINVAL"
            end
            if rec.open[ch] then
                rec.open[ch] = nil
                rec.count = rec.count - 1
            end
            return true
        end
        function api.is_open(ch)
            return rec.open[ch] == true
        end
        function api.close_all()
            rec.open = {}
            rec.count = 0
            return true
        end
        function api.transmit(ch, reply, payload)
            if not valid_channel(ch) or not valid_channel(reply) then
                return nil, "EINVAL"
            end
            local _, ok = deep_copy(payload)
            if not ok then
                return nil, "EINVAL"
            end
            for _, other in ipairs(net.modems) do
                if other ~= rec and other.wireless == rec.wireless and other.open[ch] then
                    local dist = nil
                    local in_range = true
                    if rec.wireless then
                        dist = distance(rec.pos, other.pos)
                        in_range = dist <= rec.range
                    end
                    if in_range and not (net.drop and net.drop(rec, other, ch, payload)) then
                        other.owner.queue("modem_message", other.name, ch, reply,
                            (deep_copy(payload)), dist)
                    end
                end
            end
            return true
        end
        modems[name] = rec
        net.modems[#net.modems + 1] = rec
        return api
    end

    --- Platform identity and capability metadata (added in M1-02; keys added in M1-08).
    -- @return table info { host, lua_version, is_color, has_bit32, keys }
    function P.info()
        return {
            host = opts.host or "ComputerCraft 1.122.0 (Mock)",
            lua_version = opts.lua_version or tostring(_VERSION or "Lua 5.2"),
            is_color = (opts.is_color ~= false),
            has_bit32 = (opts.has_bit32 ~= false),
            keys = opts.keys or { enter = 257, backspace = 259 },
        }
    end

    --- Initialize (nothing to do). @return boolean ok
    function P.init()
        return true
    end

    --- Self-test of the mock itself. @return boolean ok @return string|nil msg
    function P.selftest()
        local id = P.start_timer(1)
        P.mock.advance(1000)
        local name, got = P.pull()
        if name ~= "timer" or got ~= id then
            return false, "timer did not fire"
        end
        local h = P.fs.open("/selftest", "w")
        if not h or not h.write("x") then
            return false, "fs write failed"
        end
        h.close()
        if P.fs.size("/selftest") ~= 1 then
            return false, "fs size mismatch"
        end
        return true
    end

    return P
end

return M
