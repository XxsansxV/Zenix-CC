-- tests/unit/platform/mock_test.lua - unit tests for kernel/platform/mock.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local mock = require("kernel.platform.mock")
local contract = require("tests.unit.platform.fs_contract")

local T = contract(function()
    local p = mock.new()
    return p.fs, "/scratch"
end)

-- Rename contract tests so they are visibly the mock's.
local out = {}
for name, fn in pairs(T) do
    out["fs_contract_" .. name] = fn
end
T = out

function T.selftest_passes()
    local ok, err = mock.new().selftest()
    assert(ok, tostring(err))
end

function T.virtual_time_is_deterministic()
    local p = mock.new({ epoch_ms = 5000 })
    assert(p.clock() == 0)
    assert(p.epoch_ms() == 5000)
    p.mock.advance(1500)
    assert(p.clock() == 1.5)
    assert(p.epoch_ms() == 6500)
end

function T.timers_fire_in_order_and_cancel()
    local p = mock.new()
    local a = p.start_timer(2)
    local b = p.start_timer(1)
    local c = p.start_timer(3)
    p.cancel_timer(c)
    assert(p.pull() == "timer")
    -- pull without advance jumps to the earliest timer (b), then a
    p = mock.new()
    a = p.start_timer(2)
    b = p.start_timer(1)
    local n1, id1 = p.pull()
    assert(n1 == "timer" and id1 == b, "earliest first")
    assert(p.clock() == 1)
    local n2, id2 = p.pull()
    assert(n2 == "timer" and id2 == a)
    assert(p.clock() == 2)
    assert(p.pull() == nil, "nothing pending returns nil")
end

function T.advance_queues_due_timers_only()
    local p = mock.new()
    local a = p.start_timer(1)
    p.start_timer(5)
    p.mock.advance(2000)
    local n, id = p.pull()
    assert(n == "timer" and id == a)
    assert(p.clock() == 2)
    -- remaining timer is due at t=5s; pull jumps there
    local _, id2 = p.pull()
    assert(id2 ~= nil and p.clock() == 5)
end

function T.queue_is_fifo_before_timers()
    local p = mock.new()
    p.start_timer(1)
    p.queue("a", 1, 2)
    p.queue("b")
    local n, x, y = p.pull()
    assert(n == "a" and x == 1 and y == 2)
    assert(p.pull() == "b")
    assert(p.pull() == "timer")
end

function T.fs_quota_enforced()
    local p = mock.new({ capacity = 10 })
    local h = assert(p.fs.open("/f", "w"))
    assert(h.write("12345678"))
    local r, e = h.write("abc")
    assert(r == nil and e == "ENOSPC")
    assert(p.fs.free_space() == 2)
    h.close()
    assert(p.fs.delete("/f"))
    assert(p.fs.free_space() == 10)
end

function T.fs_normalizes_paths()
    local p = mock.new()
    local h = assert(p.fs.open("/a/b/../c.txt", "w"))
    h.write("x")
    h.close()
    assert(p.fs.exists("/a/c.txt"))
    assert(p.fs.exists("a//c.txt"))
end

function T.console_captures_output()
    local p = mock.new({ width = 10, height = 4 })
    local w, h = p.console.size()
    assert(w == 10 and h == 4)
    p.console.write("hi ")
    p.console.write("there")
    assert(p.mock.console_text() == "hi there")
    p.console.clear()
    assert(p.mock.console_text() == "")
end

function T.wired_modems_deliver_and_respect_channels()
    local net = mock.new_network()
    local a, b = mock.new(), mock.new()
    local ma = a.mock.add_modem("top", { net = net })
    local mb = b.mock.add_modem("top", { net = net })
    assert(ma.is_wireless() == false)
    assert(mb.open(7))
    assert(ma.transmit(8, 1, "closed") == true)
    assert(b.pull() == nil, "channel not open: no delivery")
    local payload = { n = 1 }
    assert(ma.transmit(7, 9, payload))
    payload.n = 2
    local ev, side, ch, reply, msg = b.pull()
    assert(ev == "modem_message" and side == "top" and ch == 7 and reply == 9)
    assert(msg.n == 1, "payload must be copied at transmit time")
    assert(a.pull() == nil, "sender does not receive its own frame")
end

function T.wireless_range_and_medium_separation()
    local net = mock.new_network()
    local a, b, c, w = mock.new(), mock.new(), mock.new(), mock.new()
    local ma = a.mock.add_modem("m", { net = net, wireless = true, pos = { x = 0, y = 0, z = 0 },
        range = 10 })
    local mb = b.mock.add_modem("m", { net = net, wireless = true, pos = { x = 6, y = 8, z = 0 } })
    local mc = c.mock.add_modem("m", { net = net, wireless = true, pos = { x = 11, y = 0, z = 0 } })
    local mw = w.mock.add_modem("m", { net = net })
    mb.open(1)
    mc.open(1)
    mw.open(1)
    assert(ma.transmit(1, 1, "x"))
    local ev, _, _, _, msg, dist = b.pull()
    assert(ev == "modem_message" and msg == "x" and dist == 10, "boundary distance is in range")
    assert(c.pull() == nil, "out of range")
    assert(w.pull() == nil, "wired modem does not hear wireless")
end

function T.channel_limit_and_validation()
    local net = mock.new_network()
    local p = mock.new()
    local m = p.mock.add_modem("top", { net = net })
    for ch = 1, 128 do
        assert(m.open(ch) == true)
    end
    local r, e = m.open(129)
    assert(r == nil and e == "EMFILE")
    assert(m.open(1) == true, "re-opening an open channel is fine")
    m.close(1)
    assert(m.open(129) == true)
    r, e = m.open(70000)
    assert(r == nil and e == "EINVAL")
    r, e = m.transmit(1, 1, function() end)
    assert(r == nil and e == "EINVAL", "functions cannot be transmitted")
    m.close_all()
    assert(not m.is_open(129))
end

function T.network_drop_hook()
    local net = mock.new_network()
    local a, b = mock.new(), mock.new()
    local ma = a.mock.add_modem("m", { net = net })
    local mb = b.mock.add_modem("m", { net = net })
    mb.open(1)
    net.drop = function() return true end
    ma.transmit(1, 1, "x")
    assert(b.pull() == nil)
    net.drop = nil
    ma.transmit(1, 1, "x")
    assert(b.pull() == "modem_message")
end

function T.modem_listing()
    local net = mock.new_network()
    local p = mock.new()
    p.mock.add_modem("right", { net = net })
    p.mock.add_modem("left", { net = net })
    assert(table.concat(p.modem.list(), ",") == "left,right")
    assert(p.modem.get("left").name == "left")
    assert(p.modem.get("none") == nil)
end

return T
