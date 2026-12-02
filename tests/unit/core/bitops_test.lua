-- tests/unit/core/bitops_test.lua - unit tests for kernel/core/bitops.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local bitops = require("kernel.core.bitops")

local T = {}

function T.selftest_passes()
    local ok, err = bitops.selftest()
    assert(ok, tostring(err))
end

function T.unsigned_and_signed_32bit()
    assert(bitops.u32(0) == 0)
    assert(bitops.u32(-1) == 0xFFFFFFFF)
    assert(bitops.u32(0x100000001) == 1)
    assert(bitops.s32(0x7FFFFFFF) == 2147483647)
    assert(bitops.s32(0x80000000) == -2147483648)
    assert(bitops.s32(0xFFFFFFFF) == -1)
end

function T.sign_extension()
    assert(bitops.sext(0x7F, 8) == 127)
    assert(bitops.sext(0x80, 8) == -128)
    assert(bitops.sext(0xFF, 8) == -1)
    assert(bitops.sext(0x800, 12) == -2048)
    assert(bitops.sext(0xFFFFFFFF, 32) == -1)
end

function T.wrapping_arith_and_flags()
    assert(bitops.add32(0xFFFFFFFF, 1) == 0)
    assert(bitops.sub32(0, 1) == 0xFFFFFFFF)

    local m = 0
    m = bitops.set_flag(m, 0x05)
    assert(bitops.has_flag(m, 0x01))
    assert(bitops.has_flag(m, 0x04))
    assert(bitops.has_flag(m, 0x05))
    assert(not bitops.has_flag(m, 0x02))
    m = bitops.clear_flag(m, 0x01)
    assert(m == 0x04)
end

return T
