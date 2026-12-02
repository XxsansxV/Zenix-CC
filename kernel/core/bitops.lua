-- kernel/core/bitops.lua - 32-bit bitwise and flag helpers over Lua's bit32.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Wraps CC:Tweaked's bit32 library (verified present in CraftOS-PC v2.8.3 and
-- real CC:Tweaked 1.122.0; docs/ccapi-notes.md §1) with signed/unsigned 32-bit
-- conversions and POSIX bitmask flag helpers.

local M = {}

local MASK32 = 0xFFFFFFFF
local SIGN32 = 0x80000000
local TWO32  = 0x100000000

M.band    = bit32.band
M.bor     = bit32.bor
M.bxor    = bit32.bxor
M.bnot    = bit32.bnot
M.lshift  = bit32.lshift
M.rshift  = bit32.rshift
M.arshift = bit32.arshift
M.lrotate = bit32.lrotate
M.rrotate = bit32.rrotate
M.extract = bit32.extract
M.replace = bit32.replace
M.btest   = bit32.btest

--- Convert any number to an unsigned 32-bit integer in [0, 0xFFFFFFFF].
-- @param v number
-- @return number
function M.u32(v)
    return bit32.band(v, MASK32)
end

--- Convert a 32-bit unsigned integer to signed two's-complement in [-2^31, 2^31-1].
-- @param v number
-- @return number
function M.s32(v)
    local u = bit32.band(v, MASK32)
    if u >= SIGN32 then
        return u - TWO32
    end
    return u
end

--- Sign-extend a `bits`-wide unsigned integer (1 <= bits <= 32).
-- @param val number
-- @param bits number Bit width (1..32).
-- @return number
function M.sext(val, bits)
    if bits >= 32 then
        return M.s32(val)
    end
    local mask = bit32.lshift(1, bits) - 1
    local u = bit32.band(val, mask)
    local sign = bit32.lshift(1, bits - 1)
    if u >= sign then
        return u - bit32.lshift(1, bits)
    end
    return u
end

--- Wrapping unsigned 32-bit addition.
function M.add32(a, b)
    return bit32.band(a + b, MASK32)
end

--- Wrapping unsigned 32-bit subtraction.
function M.sub32(a, b)
    return bit32.band(a - b, MASK32)
end

--- Return true iff all bits in `flag` are set in `mask`.
function M.has_flag(mask, flag)
    return bit32.band(mask, flag) == flag
end

--- Return `mask` with all bits in `flag` set.
function M.set_flag(mask, flag)
    return bit32.bor(mask, flag)
end

--- Return `mask` with all bits in `flag` cleared.
function M.clear_flag(mask, flag)
    return bit32.band(mask, bit32.bnot(flag))
end

--- Initialize module (no-op). @return boolean ok
function M.init()
    return true
end

--- Self-test: verify 32-bit wrap, sign extension, and flag helpers.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    if M.u32(-1) ~= 0xFFFFFFFF or M.s32(0xFFFFFFFF) ~= -1 then
        return false, "u32/s32 conversion failed"
    end
    if M.sext(0xFFF, 12) ~= -1 or M.sext(0x7FF, 12) ~= 2047 then
        return false, "sext(12) failed"
    end
    if M.add32(0xFFFFFFFF, 2) ~= 1 or M.sub32(0, 1) ~= 0xFFFFFFFF then
        return false, "add32/sub32 wrap failed"
    end
    local f = M.set_flag(0, 0x06)
    if not M.has_flag(f, 0x02) or M.clear_flag(f, 0x02) ~= 0x04 then
        return false, "flag helpers failed"
    end
    return true
end

return M
