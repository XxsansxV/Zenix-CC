-- tests/unit/boot/boot_test.lua - unit tests for kernel/boot.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local boot = require("kernel.boot")

local T = {}

function T.selftest_passes()
    local ok, err = boot.selftest()
    assert(ok == true, "boot.selftest failed: " .. tostring(err))
end

function T.identity_constants()
    assert(boot.OS_NAME == "Zenix-CC", "unexpected OS_NAME: " .. tostring(boot.OS_NAME))
    assert(type(boot.VERSION) == "string" and boot.VERSION ~= "", "VERSION must be a string")
end

return T
