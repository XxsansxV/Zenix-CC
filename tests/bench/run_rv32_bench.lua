-- tests/bench/run_rv32_bench.lua - runnable entry script for the M0-06 RV32I benchmark.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Works both in CraftOS-PC (headless or interactive) and on a real Minecraft 1.21.1
-- CC:Tweaked computer (when the repo is copied to the computer's root).
--
-- Usage in CraftOS-PC headless:
--   craftos --headless -d /tmp/zx-rv32 --mount-ro zenix=$PWD \
--     --script tests/bench/run_rv32_bench.lua
-- Usage in-game (from computer root):
--   tests/bench/run_rv32_bench.lua
--
-- Optional args: [alu_n] [mem_rounds] [xor_iters] [slice_budget]
-- Note: this is a benchmark driver script (like tools/test-driver.lua), not a kernel module.

local args = { ... }

if fs and fs.isDir("/zenix") then
    package.path = "/zenix/?.lua;/zenix/?/init.lua;" .. package.path
else
    package.path = "/?.lua;/?/init.lua;" .. package.path
end

local bench = require("tests.bench.rv32_bench")

local opts = {
    alu_n = tonumber(args[1]) or 200000,
    mem_len = 256,
    mem_rounds = tonumber(args[2]) or 400,
    xor_iters = tonumber(args[3]) or 100000,
    slice_budget = tonumber(args[4]) or 10000,
    yield = true,
}

local lines = {}
local function emit(s)
    lines[#lines + 1] = s
    print(s)
end

emit("Zenix-CC M0-06 RV32I Benchmark")
emit("Host: " .. tostring(_HOST or "unknown") .. " | Lua: " .. tostring(_VERSION))
emit("Slice budget: " .. tostring(opts.slice_budget) .. " instructions")
emit("")
emit("| Workload | Mode | Instructions | Slices | Elapsed (ms) | Speed (kIPS) | Verified |")
emit("|---|---|---:|---:|---:|---:|---|")

local results = bench.run_benchmarks(opts)
for _, r in ipairs(results) do
    local kips = r.elapsed_ms > 0 and string.format("%.1f", r.ips / 1000) or "n/a"
    emit(string.format(
        "| %s | %s | %d | %d | %d | %s | %s |",
        r.name, r.mode, r.instructions, r.slices, r.elapsed_ms, kips, r.ok and "PASS" or "FAIL"
    ))
end

if fs and fs.open then
    local h = fs.open("/rv32-bench-result.txt", "w")
    if h then
        h.write(table.concat(lines, "\n") .. "\n")
        h.close()
    end
end

if args[1] == "--shutdown" or (fs and fs.isDir("/zenix")) then
    if os and os.shutdown then
        os.shutdown()
    end
end
