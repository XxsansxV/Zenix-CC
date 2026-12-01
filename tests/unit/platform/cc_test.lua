-- tests/unit/platform/cc_test.lua - tests for the real CC backend (kernel/platform/cc.lua).
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Runs in CraftOS-PC through tools/run-tests. Uses a scratch directory on the
-- computer's writable root, removed before each test. Modem behaviour is not
-- covered here (needs periphemu, CraftOS-PC only); see docs/decisions/0002.

local cc = require("kernel.platform.cc")
local contract = require("tests.unit.platform.fs_contract")

local SCRATCH = "/zenix-fs-scratch"

local T = contract(function()
    assert(cc.fs.delete(SCRATCH))
    assert(cc.fs.make_dir(SCRATCH))
    return cc.fs, SCRATCH
end)

local out = {}
for name, fn in pairs(T) do
    out["fs_contract_" .. name] = function()
        fn()
        cc.fs.delete(SCRATCH)
    end
end
T = out

function T.selftest_passes()
    local ok, err = cc.selftest()
    assert(ok, tostring(err))
end

function T.time_sources()
    local c1 = cc.clock()
    assert(type(c1) == "number" and cc.clock() >= c1)
    assert(math.type == nil or math.type(cc.epoch_ms()) ~= nil)
    assert(type(cc.epoch_ms()) == "number" and cc.epoch_ms() > 1600000000000)
end

function T.timer_roundtrip()
    local id = cc.start_timer(0.05)
    for _ = 1, 200 do
        local name, got = cc.pull()
        if name == "timer" and got == id then
            return
        end
    end
    error("timer event not received")
end

function T.cancelled_timer_does_not_fire()
    local dead = cc.start_timer(0.05)
    cc.cancel_timer(dead)
    local live = cc.start_timer(0.2)
    for _ = 1, 200 do
        local name, got = cc.pull()
        assert(not (name == "timer" and got == dead), "cancelled timer fired")
        if name == "timer" and got == live then
            return
        end
    end
    error("live timer not received")
end

function T.queue_and_pull()
    cc.queue("zenix_test_event", 1, "two")
    for _ = 1, 50 do
        local name, a, b = cc.pull()
        if name == "zenix_test_event" then
            assert(a == 1 and b == "two")
            return
        end
    end
    error("queued event not received")
end

function T.console_size()
    local w, h = cc.console.size()
    assert(type(w) == "number" and type(h) == "number" and w > 0 and h > 0)
end

function T.modem_listing_is_a_table()
    assert(type(cc.modem.list()) == "table")
    assert(cc.modem.get("no-such-modem") == nil)
end

return T
