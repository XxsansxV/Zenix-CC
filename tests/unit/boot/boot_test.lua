-- tests/unit/boot/boot_test.lua - unit tests for kernel/boot.lua (M1-02).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local boot = require("kernel.boot")

local T = {}

local function with_mock(opts, fn)
    local m = mock.new(opts)
    platform.set(m)
    local ok, err = pcall(fn, m)
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_mock({}, function()
        local ok, err = boot.selftest()
        assert(ok == true, "boot.selftest failed: " .. tostring(err))
    end)
end

function T.identity_constants()
    assert(boot.OS_NAME == "Zenix-CC", "unexpected OS_NAME: " .. tostring(boot.OS_NAME))
    assert(type(boot.VERSION) == "string" and boot.VERSION ~= "", "VERSION must be a string")
end

function T.healthy_platform_boots_without_warnings()
    with_mock({
        host = "ComputerCraft 1.122.0 (Minecraft 1.21.1)",
        capacity = 64 * 1024 * 1024,
        is_color = true,
        has_bit32 = true,
    }, function(m)
        local net = mock.new_network()
        m.mock.add_modem("back", { net = net })

        local ok, rep = boot.init({ console_level = log.WARN })
        assert(ok == true, "expected clean boot")
        assert(#rep.errors == 0, "expected 0 errors")
        assert(#rep.warnings == 0, "expected 0 warnings, got " .. tostring(rep.warnings[1]))
        assert(m.mock.console_text():find("Zenix-CC", 1, true), "banner must be printed")

        local entries = log.read()
        assert(#entries >= 3, "boot steps should be logged")
    end)
end

function T.actionable_warnings_on_default_quota_basic_computer_no_modem()
    with_mock({
        host = "ComputerCraft 1.122.0 (Minecraft 1.21.1)",
        capacity = 1000000,
        is_color = false,
        has_bit32 = true,
    }, function(m)
        local ok, rep = boot.init({ console_level = log.WARN })
        assert(ok == true, "warnings must not block boot")
        assert(#rep.warnings == 3, "expected 3 warnings, got " .. tostring(#rep.warnings))

        local joined = table.concat(rep.warnings, "\n")
        assert(joined:find("computer_space_limit", 1, true), "must cite config key")
        assert(joined:find("Advanced Computer", 1, true), "must cite Advanced Computer")
        assert(joined:find("no modem attached", 1, true), "must note missing modem")
        assert(m.mock.console_text():find("<WARN> boot:", 1, true),
            "warnings must mirror to console during boot")
    end)
end

function T.missing_bit32_is_fatal_enodev()
    with_mock({
        capacity = 64 * 1024 * 1024,
        has_bit32 = false,
    }, function()
        local ok, err, rep = boot.init({ quiet = true })
        assert(ok == nil, "missing bit32 must fail boot")
        assert(err == errno.ENODEV, "expected ENODEV, got " .. tostring(err))
        assert(rep and #rep.errors == 1 and rep.errors[1]:find("bit32", 1, true))
    end)
end

return T
