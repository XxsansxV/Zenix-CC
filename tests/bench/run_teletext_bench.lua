-- tests/bench/run_teletext_bench.lua - runnable M0-07 teletext framebuffer benchmark.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Draws a 16-color gradient + moving rectangle using the 2x3 teletext sub-pixel
-- scheme on the computer terminal and on any attached monitors (at scale 1.0 and
-- scale 0.5), measuring FPS for both full-frame redraw and dirty-row flushing.
--
-- Usage in CraftOS-PC headless:
--   craftos --headless -d /tmp/zx-fb --mount-ro zenix=$PWD \
--     --script tests/bench/run_teletext_bench.lua
-- Usage in-game (from computer root):
--   tests/bench/run_teletext_bench.lua [frames]
--
-- Note: benchmark driver script under tests/bench/ (not a kernel module).

local args = { ... }
local frames = tonumber(args[1]) or 60

if fs and fs.isDir("/zenix") then
    package.path = "/zenix/?.lua;/zenix/?/init.lua;" .. package.path
else
    package.path = "/?.lua;/?/init.lua;" .. package.path
end

local fb = require("tests.bench.teletext_fb")

local lines = {}
local function emit(s)
    lines[#lines + 1] = s
end

emit("# Zenix-CC M0-07 Teletext Framebuffer Benchmark")
emit("Host: " .. tostring(_HOST or "unknown") .. " | Lua: " .. tostring(_VERSION))
emit("Frames per run: " .. tostring(frames))
emit("")
emit("| Target | Chars | Sub-px (2x3) | Mode | Rows blitted | Elapsed (ms) | FPS | ms/frame |")
emit("|---|---|---|---|---:|---:|---:|---:|")

local function run_target(label, target)
    for _, dirty_only in ipairs({ false, true }) do
        local r = fb.bench_moving_rect(target, {
            frames = frames,
            dirty_only = dirty_only,
            yield = true,
            palette = true,
        })
        local fps_s = r.elapsed_ms > 0 and string.format("%.1f", r.fps) or "n/a"
        local mspf_s = string.format("%.2f", r.ms_per_frame)
        emit(string.format(
            "| %s | %dx%d | %dx%d | %s | %d | %d | %s | %s |",
            label, r.w_chars, r.h_chars, r.w_px, r.h_px,
            r.mode, r.rows_blitted, r.elapsed_ms, fps_s, mspf_s
        ))
    end
end

-- 1. Computer terminal
run_target("term", term)

-- 2. Attached monitors (if any)
local monitors = {}
if peripheral and peripheral.getNames then
    for _, name in ipairs(peripheral.getNames()) do
        if peripheral.getType(name) == "monitor" then
            monitors[#monitors + 1] = name
        end
    end
end
table.sort(monitors)

for _, name in ipairs(monitors) do
    local mon = peripheral.wrap(name)
    for _, sc in ipairs({ 1.0, 0.5 }) do
        mon.setTextScale(sc)
        run_target(string.format("%s (scale=%.1f)", name, sc), mon)
    end
    mon.setTextScale(1.0)
end

-- Clear terminal and print summary table cleanly
term.setBackgroundColor(colors.black)
term.setTextColor(colors.white)
term.clear()
term.setCursorPos(1, 1)
for _, line in ipairs(lines) do
    print(line)
end

if fs and fs.open then
    local h = fs.open("/teletext-bench-result.txt", "w")
    if h then
        h.write(table.concat(lines, "\n") .. "\n")
        h.close()
        print("Saved report to /teletext-bench-result.txt")
    end
end

if fs and fs.isDir("/zenix") and os and os.shutdown then
    os.shutdown()
end
