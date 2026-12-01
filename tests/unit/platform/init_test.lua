-- tests/unit/platform/init_test.lua - unit tests for kernel/platform/init.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")

local T = {}

function T.set_get_reset()
    local m = mock.new()
    platform.set(m)
    assert(platform.get() == m)
    platform.reset()
    local real = platform.get()
    assert(real ~= m and type(real.pull) == "function", "reset must fall back to cc backend")
    platform.reset()
end

function T.selftest_passes()
    local ok, err = platform.selftest()
    assert(ok, tostring(err))
end

return T
