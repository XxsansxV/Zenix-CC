-- tests/unit/core/util_test.lua - unit tests for kernel/core/util.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local errno = require("kernel.core.errno")
local util = require("kernel.core.util")

local T = {}

function T.selftest_passes()
    local ok, err = util.selftest()
    assert(ok, tostring(err))
end

function T.copy_and_cycle_guard()
    local src = { a = 1, b = { c = 2 } }
    local sh = util.shallow_copy(src)
    assert(sh ~= src and sh.b == src.b)

    local dp, err = util.deep_copy(src)
    assert(err == nil and dp ~= src and dp.b ~= src.b and dp.b.c == 2)

    local cyc = {}
    cyc.x = cyc
    local r, cerr = util.deep_copy(cyc)
    assert(r == nil and cerr == errno.EINVAL)

    local deep = { { { { 1 } } } }
    local r2, derr = util.deep_copy(deep, 2)
    assert(r2 == nil and derr == errno.EINVAL)
end

function T.string_helpers()
    local p = util.split("a.b.c", ".")
    assert(#p == 3 and p[1] == "a" and p[2] == "b" and p[3] == "c")

    local p2 = util.split("a:b:c:d", ":", 2)
    assert(#p2 == 2 and p2[1] == "a" and p2[2] == "b:c:d")

    local bad, err = util.split("abc", "")
    assert(bad == nil and err == errno.EINVAL)

    assert(util.trim("  hi \t\n ") == "hi")
    assert(util.starts_with("/dev/tty0", "/dev/"))
    assert(util.ends_with("boot.lua", ".lua"))
    assert(util.ends_with("x", ""))
end

function T.numeric_and_endian_packing()
    assert(util.clamp(-5, 0, 10) == 0)
    assert(util.clamp(15, 0, 10) == 10)
    assert(util.clamp(5, 0, 10) == 5)

    assert(util.is_integer(42) and util.is_integer(-7) and util.is_integer(0))
    assert(not util.is_integer(1.5))
    assert(not util.is_integer("42"))
    assert(not util.is_integer(0 / 0))
    assert(not util.is_integer(math.huge))

    local b16 = util.pack_u16_be(0x0806)
    assert(#b16 == 2 and util.unpack_u16_be(b16) == 0x0806)

    local b32 = util.pack_u32_be(0xDEADBEEF)
    assert(#b32 == 4 and string.byte(b32, 1) == 0xDE and util.unpack_u32_be(b32) == 0xDEADBEEF)

    local l32 = util.pack_u32_le(0xDEADBEEF)
    assert(#l32 == 4 and string.byte(l32, 1) == 0xEF and util.unpack_u32_le(l32) == 0xDEADBEEF)

    local bad, err = util.unpack_u32_be("ab")
    assert(bad == nil and err == errno.EINVAL)
end

return T
