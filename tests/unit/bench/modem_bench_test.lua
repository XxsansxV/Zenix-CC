-- tests/unit/bench/modem_bench_test.lua - unit tests for M0-08 modem benchmark spike.
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local bench = require("tests.bench.modem_bench")

local T = {}

function T.selftest_passes()
    local ok, err = bench.selftest()
    assert(ok, tostring(err))
end

function T.self_bench_runs_on_mock_wired()
    local net = mock.new_network()
    local p = mock.new()
    p.mock.add_modem("left", { net = net, wireless = false })
    p.mock.add_modem("right", { net = net, wireless = false })
    platform.set(p)
    local rep = bench.run_self_bench("left", "right", {
        sizes = { 64, 1500, 4096 },
        rtt_iters = 5,
        unpaced_bursts = { 16 },
        paced_frames = 32,
        paced_win = 8,
    })
    platform.reset()

    assert(rep.tx_wireless == false)
    assert(#rep.sizes == 3)
    for _, s in ipairs(rep.sizes) do
        assert(s.tx_ok and s.rx_ok and s.binary_ok, "size " .. tostring(s.bytes) .. " failed")
    end
    assert(rep.bursts[1].received == 16 and rep.bursts[1].loss_pct == 0)
    assert(rep.bursts[2].received == 32 and rep.bursts[2].loss_pct == 0)
end

function T.self_bench_detects_wireless_distance_and_loss()
    local net = mock.new_network()
    local p = mock.new()
    p.mock.add_modem("left", {
        net = net, wireless = true, pos = { x = 0, y = 0, z = 0 }, range = 64,
    })
    p.mock.add_modem("right", {
        net = net, wireless = true, pos = { x = 3, y = 4, z = 0 }, range = 64,
    })
    -- Drop every 2nd transmission during burst test
    local seq = 0
    net.drop = function()
        seq = seq + 1
        return (seq % 2) == 0
    end
    platform.set(p)
    local rep = bench.run_self_bench("left", "right", {
        sizes = { 64 },
        rtt_iters = 2,
        unpaced_bursts = { 10 },
        paced_frames = 10,
        paced_win = 5,
    })
    platform.reset()

    assert(rep.tx_wireless == true)
    assert(rep.distance == 5, "expected wireless distance 5, got " .. tostring(rep.distance))
    assert(rep.bursts[1].loss_pct > 0, "expected packet loss to be detected")
end

return T
