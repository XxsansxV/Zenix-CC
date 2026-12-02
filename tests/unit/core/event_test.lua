-- tests/unit/core/event_test.lua - unit tests for kernel/core/event.lua (M1-03).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")

local T = {}

local function with_mock(fn)
    local m = mock.new()
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    local ok, err = pcall(fn, m)
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_mock(function()
        local ok, err = event.selftest()
        assert(ok, tostring(err))
    end)
end

function T.register_order_once_and_off()
    with_mock(function()
        local trace = {}
        local id1 = assert(event.on("key", function(ev, code)
            trace[#trace + 1] = "h1:" .. ev .. ":" .. tostring(code)
        end))
        local id2 = assert(event.once("key", function(_, code)
            trace[#trace + 1] = "once:" .. tostring(code)
        end))
        local id3 = assert(event.on("*", function(ev, code)
            trace[#trace + 1] = "wild:" .. ev .. ":" .. tostring(code)
        end))

        assert(event.dispatch("key", 65) == 3)
        assert(event.dispatch("key", 66) == 2)
        assert(event.off(id1) == true)
        assert(event.off(id2) == nil) -- already removed by once
        assert(event.dispatch("key", 67) == 1)
        assert(event.off(id3) == true)
        assert(event.stats().handler_count == 0)

        assert(table.concat(trace, ",") ==
            "h1:key:65,once:65,wild:key:65,h1:key:66,wild:key:66,wild:key:67")
    end)
end

function T.handler_error_is_isolated_and_logged()
    with_mock(function()
        local second_ran = false
        event.on("modem_message", function()
            error("driver boom")
        end)
        event.on("modem_message", function()
            second_ran = true
        end)

        assert(event.dispatch("modem_message", "back", 1) == 2)
        assert(second_ran == true, "subsequent handlers must still run")
        assert(event.stats().errors == 1)
        local entries = log.read()
        assert(#entries == 1 and entries[1].level == log.ERR
            and entries[1].msg:find("driver boom", 1, true))
    end)
end

function T.self_unregister_during_dispatch_is_safe()
    with_mock(function()
        local count = 0
        local id
        id = event.on("timer", function()
            count = count + 1
            event.off(id)
        end)
        event.dispatch("timer", 1)
        event.dispatch("timer", 2)
        assert(count == 1)
    end)
end

function T.poll_once_and_drain_route_platform_events()
    with_mock(function(m)
        local got = {}
        event.on("char", function(_, ch)
            got[#got + 1] = ch
        end)

        m.queue("char", "a")
        m.queue("char", "b")
        m.queue("char", "c")

        assert(event.poll_once() == "char")
        local n = event.drain()
        assert(n == 2, "expected 2 remaining drained, got " .. tostring(n))
        assert(table.concat(got, "") == "abc")
        assert(event.poll_once() == nil, "queue must be empty after drain")
    end)
end

function T.validation_and_handler_cap()
    with_mock(function()
        local r, err = event.on("", function() end)
        assert(r == nil and err == errno.EINVAL)
        r, err = event.on("x", "not-a-fn")
        assert(r == nil and err == errno.EINVAL)
        r, err = event.off(9999)
        assert(r == nil and err == errno.ENOENT)

        for _ = 1, event.MAX_HANDLERS_PER_EVENT do
            assert(event.on("cap_ev", function() end) ~= nil)
        end
        r, err = event.on("cap_ev", function() end)
        assert(r == nil and err == errno.ENOMEM, "expected ENOMEM at handler cap")
    end)
end

return T
