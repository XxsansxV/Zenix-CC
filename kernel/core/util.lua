-- kernel/core/util.lua - general-purpose bounded kernel utility functions.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Pure Lua helpers used across kernel subsystems: bounded table copies, literal
-- string splitting/trimming, integer validation, and big/little-endian binary
-- packing for networking (BE) and RV32/ELF (LE).

local errno = require("kernel.core.errno")

local M = {}

M.DEFAULT_MAX_DEPTH = 32

--- Shallow-copy a table.
-- @param tbl table
-- @return table copy
function M.shallow_copy(tbl)
    local out = {}
    for k, v in pairs(tbl) do
        out[k] = v
    end
    return out
end

local function deep_copy_impl(val, depth, max_depth, active)
    if type(val) ~= "table" then
        return val
    end
    if depth > max_depth or active[val] then
        return nil, errno.EINVAL
    end
    active[val] = true
    local out = {}
    for k, v in pairs(val) do
        local ck, err1 = deep_copy_impl(k, depth + 1, max_depth, active)
        if err1 then
            active[val] = nil
            return nil, err1
        end
        local cv, err2 = deep_copy_impl(v, depth + 1, max_depth, active)
        if err2 then
            active[val] = nil
            return nil, err2
        end
        out[ck] = cv
    end
    active[val] = nil
    return out
end

--- Deep-copy a value with an explicit recursion depth budget and cycle guard.
-- @param val any
-- @param max_depth number|nil Default M.DEFAULT_MAX_DEPTH (32).
-- @return any|nil copy
-- @return number|nil err errno.EINVAL on cycle or exceeded depth.
function M.deep_copy(val, max_depth)
    return deep_copy_impl(val, 0, max_depth or M.DEFAULT_MAX_DEPTH, {})
end

--- Clamp `val` into [lo, hi].
function M.clamp(val, lo, hi)
    if val < lo then
        return lo
    end
    if val > hi then
        return hi
    end
    return val
end

--- Return true iff `v` is a finite integer number.
function M.is_integer(v)
    return type(v) == "number" and v == v and v ~= math.huge
        and v ~= -math.huge and v % 1 == 0
end

--- Split `str` by literal separator `sep` (no Lua pattern interpretation).
-- @param str string
-- @param sep string Non-empty literal separator.
-- @param max_parts number|nil Optional maximum number of resulting parts.
-- @return table|nil parts
-- @return number|nil err errno.EINVAL if sep is empty or non-string.
function M.split(str, sep, max_parts)
    if type(str) ~= "string" or type(sep) ~= "string" or #sep == 0 then
        return nil, errno.EINVAL
    end
    local out = {}
    local start = 1
    local sep_len = #sep
    while true do
        if max_parts and #out >= max_parts - 1 then
            out[#out + 1] = str:sub(start)
            break
        end
        local pos = str:find(sep, start, true)
        if not pos then
            out[#out + 1] = str:sub(start)
            break
        end
        out[#out + 1] = str:sub(start, pos - 1)
        start = pos + sep_len
    end
    return out
end

--- Strip leading and trailing ASCII whitespace.
function M.trim(str)
    return (str:gsub("^%s+", ""):gsub("%s+$", ""))
end

--- Literal prefix test.
function M.starts_with(str, prefix)
    return str:sub(1, #prefix) == prefix
end

--- Literal suffix test.
function M.ends_with(str, suffix)
    return #suffix == 0 or str:sub(-#suffix) == suffix
end

--- Pack unsigned 16-bit integer as 2 big-endian bytes.
function M.pack_u16_be(n)
    local u = bit32.band(n, 0xFFFF)
    return string.char(bit32.rshift(u, 8), bit32.band(u, 0xFF))
end

--- Unpack unsigned 16-bit big-endian integer from `s` at 1-based `pos`.
function M.unpack_u16_be(s, pos)
    local i = pos or 1
    local b1, b2 = string.byte(s, i, i + 1)
    if not b2 then
        return nil, errno.EINVAL
    end
    return b1 * 256 + b2
end

--- Pack unsigned 32-bit integer as 4 big-endian bytes.
function M.pack_u32_be(n)
    local u = bit32.band(n, 0xFFFFFFFF)
    return string.char(
        bit32.band(bit32.rshift(u, 24), 0xFF),
        bit32.band(bit32.rshift(u, 16), 0xFF),
        bit32.band(bit32.rshift(u, 8), 0xFF),
        bit32.band(u, 0xFF)
    )
end

--- Unpack unsigned 32-bit big-endian integer from `s` at 1-based `pos`.
function M.unpack_u32_be(s, pos)
    local i = pos or 1
    local b1, b2, b3, b4 = string.byte(s, i, i + 3)
    if not b4 then
        return nil, errno.EINVAL
    end
    return ((b1 * 256 + b2) * 256 + b3) * 256 + b4
end

--- Pack unsigned 32-bit integer as 4 little-endian bytes.
function M.pack_u32_le(n)
    local u = bit32.band(n, 0xFFFFFFFF)
    return string.char(
        bit32.band(u, 0xFF),
        bit32.band(bit32.rshift(u, 8), 0xFF),
        bit32.band(bit32.rshift(u, 16), 0xFF),
        bit32.band(bit32.rshift(u, 24), 0xFF)
    )
end

--- Unpack unsigned 32-bit little-endian integer from `s` at 1-based `pos`.
function M.unpack_u32_le(s, pos)
    local i = pos or 1
    local b1, b2, b3, b4 = string.byte(s, i, i + 3)
    if not b4 then
        return nil, errno.EINVAL
    end
    return ((b4 * 256 + b3) * 256 + b2) * 256 + b1
end

--- Initialize module (no-op). @return boolean ok
function M.init()
    return true
end

--- Self-test: verify split, deep_copy cycle guard, and endian packing.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local parts = M.split("a.b.c", ".")
    if not parts or #parts ~= 3 or parts[2] ~= "b" then
        return false, "split failed"
    end
    local cyc = {}
    cyc.self = cyc
    local r, err = M.deep_copy(cyc)
    if r ~= nil or err ~= errno.EINVAL then
        return false, "cycle guard failed"
    end
    if M.unpack_u32_be(M.pack_u32_be(0x12345678)) ~= 0x12345678 then
        return false, "u32_be roundtrip failed"
    end
    if M.unpack_u32_le(M.pack_u32_le(0x12345678)) ~= 0x12345678 then
        return false, "u32_le roundtrip failed"
    end
    return true
end

return M
