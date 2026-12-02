-- tests/bench/run_modem_bench.lua - runnable M0-08 modem throughput benchmark.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Usage:
--   1. CraftOS-PC headless (auto-creates 2 periphemu wired modems):
--        craftos --headless -d /tmp/zx-modem --mount-ro zenix=$PWD \
--          --script tests/bench/run_modem_bench.lua
--   2. Real Minecraft 1.21.1 + CC:Tweaked (single computer with 2 modems):
--        tests/bench/run_modem_bench.lua self [tx_side] [rx_side]
--   3. Real Minecraft 1.21.1 + CC:Tweaked (two computers, wired or wireless):
--        Computer B: tests/bench/run_modem_bench.lua responder [side]
--        Computer A: tests/bench/run_modem_bench.lua sender [side]
--
-- Note: benchmark driver script under tests/bench/ (not a kernel module).

local args = { ... }
local mode = args[1] or "self"

if fs and fs.isDir("/zenix") then
    package.path = "/zenix/?.lua;/zenix/?/init.lua;" .. package.path
else
    package.path = "/?.lua;/?/init.lua;" .. package.path
end

local platform = require("kernel.platform")
local bench = require("tests.bench.modem_bench")

local plat = platform.get()
local created = {}

local function ensure_modems(need)
    local list = plat.modem.list()
    if #list < need and periphemu and periphemu.create then
        for _, side in ipairs({ "left", "right" }) do
            if #plat.modem.list() < need and not plat.modem.get(side) then
                if pcall(periphemu.create, side, "modem") then
                    created[#created + 1] = side
                end
            end
        end
        list = plat.modem.list()
    end
    return list
end

local function cleanup()
    if periphemu and periphemu.remove then
        for _, side in ipairs(created) do
            pcall(periphemu.remove, side)
        end
    end
end

local host_info = tostring(_HOST or "unknown") .. " | Lua: " .. tostring(_VERSION)

if mode == "responder" then
    local list = ensure_modems(1)
    local side = args[2] or list[1]
    assert(side, "no modem attached for responder")
    print("Zenix-CC M0-08 responder listening on " .. side .. " (ch " .. bench.DATA_CH .. ")...")
    bench.run_responder(side)
    print("Responder finished.")
    cleanup()
    return
end

local report
if mode == "sender" then
    local list = ensure_modems(1)
    local side = args[2] or list[1]
    assert(side, "no modem attached for sender")
    print("Zenix-CC M0-08 sender running on " .. side .. "...")
    report = bench.run_sender(side)
else
    local list = ensure_modems(2)
    local tx = args[2] or list[1]
    local rx = args[3] or list[2]
    assert(tx and rx, "need 2 modems for self mode (or use responder/sender on 2 computers)")
    report = bench.run_self_bench(tx, rx)
end

local lines = bench.format_report(report, host_info)
for _, line in ipairs(lines) do
    print(line)
end

if fs and fs.open then
    local h = fs.open("/modem-bench-result.txt", "w")
    if h then
        h.write(table.concat(lines, "\n") .. "\n")
        h.close()
        print("Saved report to /modem-bench-result.txt")
    end
end

cleanup()
if fs and fs.isDir("/zenix") and os and os.shutdown then
    os.shutdown()
end
