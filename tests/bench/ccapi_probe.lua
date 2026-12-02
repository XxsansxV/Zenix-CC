-- tests/bench/ccapi_probe.lua - M0-05 reproducible CC:Tweaked / CraftOS-PC API probe.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Verifies facts for docs/ccapi-notes.md in both CraftOS-PC and real Minecraft 1.21.1
-- + CC:Tweaked: yield limits, fs attributes & quota, modem channel limits, monitor
-- sizes, teletext characters, and event queue behaviour.
--
-- Usage in CraftOS-PC headless:
--   craftos --headless -d /tmp/zx-probe --mount-ro zenix=$PWD \
--     --script tests/bench/ccapi_probe.lua
-- Usage in-game (from computer root):
--   tests/bench/ccapi_probe.lua
--
-- Optional flags:
--   --no-yield    skip the busy-loop yield timeout test
--   --quota-test  force the quota exhaustion test even if free space > 4 MiB
--
-- Note: this is a standalone API probe script under tests/bench/ (not a kernel
-- module), so it intentionally calls CC globals directly to measure them.

local args = { ... }
local skip_yield = false
local force_quota = false
for _, a in ipairs(args) do
    if a == "--no-yield" then
        skip_yield = true
    elseif a == "--quota-test" then
        force_quota = true
    end
end

local lines = {}
local function emit(s)
    lines[#lines + 1] = s
    print(s)
end

local function fmt_pcall(ok, ...)
    local r = table.pack(...)
    local parts = { "ok=" .. tostring(ok) }
    for i = 1, r.n do
        parts[#parts + 1] = tostring(r[i])
    end
    return table.concat(parts, " | ")
end

local function clean_yield()
    os.queueEvent("zx_probe_yield")
    for _ = 1, 64 do
        local ev = os.pullEventRaw()
        if ev == "zx_probe_yield" then
            return
        end
    end
end

emit("# Zenix-CC M0-05 CC API Probe Result")
emit("host: " .. tostring(_HOST or "unknown"))
emit("lua_version: " .. tostring(_VERSION))
emit("debug_lib: " .. tostring(type(debug)))
emit("bit32_lib: " .. tostring(type(bit32)))
emit("periphemu_lib: " .. tostring(type(periphemu)))
emit("")

----------------------------------------------------------------------------
-- 1. Clocks & yield roundtrip cost
----------------------------------------------------------------------------
emit("## 1. Clocks and Yield")
local c0 = os.clock()
local e0 = os.epoch("utc")
for _ = 1, 100 do
    clean_yield()
end
local c1 = os.clock()
local e1 = os.epoch("utc")
emit(string.format("yield_100_roundtrips: epoch_dt_ms=%d clock_dt_s=%.3f", e1 - e0, c1 - c0))

if skip_yield then
    emit("yield_timeout_test: skipped (--no-yield)")
else
    local t0 = os.epoch("utc")
    local ok, err = pcall(function()
        local x = 0
        while true do
            x = x + 1
        end
    end)
    local dt = os.epoch("utc") - t0
    -- Immediately yield so Cobalt resets its abort watchdog cleanly.
    clean_yield()
    emit(string.format(
        "yield_timeout_test: ok=%s dt_ms=%d err=%s",
        tostring(ok), dt, tostring(err)
    ))
end
emit("")

----------------------------------------------------------------------------
-- 2. Filesystem attributes, semantics, and quota
----------------------------------------------------------------------------
emit("## 2. Filesystem (fs)")
local cap = fs.getCapacity("/")
local free = fs.getFreeSpace("/")
emit("capacity_bytes: " .. tostring(cap))
emit("free_space_bytes: " .. tostring(free))

local function dump_attrs(path)
    local ok, attr = pcall(fs.attributes, path)
    if not ok or type(attr) ~= "table" then
        return "ERR(" .. tostring(attr) .. ")"
    end
    local keys = {}
    for k, v in pairs(attr) do
        keys[#keys + 1] = k .. "=" .. type(v) .. "(" .. tostring(v) .. ")"
    end
    table.sort(keys)
    return table.concat(keys, ", ")
end

emit("attributes_root: " .. dump_attrs("/"))

local SCRATCH = "/zx-probe-fs"
fs.delete(SCRATCH)
fs.makeDir(SCRATCH)
local wh = fs.open(SCRATCH .. "/f.bin", "wb")
wh.write("hello")
wh.close()
local wh2 = fs.open(SCRATCH .. "/f2.bin", "wb")
wh2.write("world")
wh2.close()
emit("attributes_file: " .. dump_attrs(SCRATCH .. "/f.bin"))
emit("delete_missing: " .. fmt_pcall(pcall(fs.delete, SCRATCH .. "/missing")))
emit("makeDir_idempotent: " .. fmt_pcall(pcall(fs.makeDir, SCRATCH)))
emit("makeDir_over_file: " .. fmt_pcall(pcall(fs.makeDir, SCRATCH .. "/f.bin")))
emit("move_onto_existing: " .. fmt_pcall(pcall(fs.move, SCRATCH .. "/f.bin", SCRATCH .. "/f2.bin")))
emit("copy_onto_existing: " .. fmt_pcall(pcall(fs.copy, SCRATCH .. "/f.bin", SCRATCH .. "/f2.bin")))
emit("combine_dotdot: " .. tostring(fs.combine("/a/b/..", "c")))

local rh = fs.open(SCRATCH .. "/f.bin", "rb")
local r1 = rh.read(2)
local r2 = rh.read(100)
local reof = rh.read(1)
local rall_eof = rh.readAll()
local sk_set = rh.seek("set", 1)
local sk_end = rh.seek("end", 0)
rh.close()
emit(string.format(
    "binary_read_seek: r2=%s rest=%s eof=%s readAll_eof=%s seek_set1=%s seek_end=%s",
    tostring(r1), tostring(r2), tostring(reof), tostring(rall_eof),
    tostring(sk_set), tostring(sk_end)
))

local free_now = fs.getFreeSpace("/")
if type(free_now) == "number" and (free_now <= 4 * 1024 * 1024 or force_quota) then
    local qpath = SCRATCH .. "/quota.bin"
    local qh, qopen_err = fs.open(qpath, "wb")
    if not qh then
        emit("quota_exhaustion: open_failed=" .. tostring(qopen_err))
    else
        local chunk = string.rep("A", 4096)
        local written = 0
        local max_chunks = math.floor(free_now / 4096) + 16
        local w_ok, w_err = true, nil
        for i = 1, max_chunks do
            w_ok, w_err = pcall(qh.write, chunk)
            if not w_ok then
                break
            end
            written = written + #chunk
            if i % 64 == 0 then
                clean_yield()
            end
        end
        local fl_ok, fl_err = pcall(qh.flush)
        local cl_ok, cl_err = pcall(qh.close)
        local final_size = fs.exists(qpath) and fs.getSize(qpath) or -1
        fs.delete(qpath)
        emit(string.format(
            "quota_exhaustion: free_before=%d wrote=%d final_size=%d write_ok=%s write_err=%s "
                .. "flush_ok=%s flush_err=%s close_ok=%s close_err=%s",
            free_now, written, final_size,
            tostring(w_ok), tostring(w_err),
            tostring(fl_ok), tostring(fl_err),
            tostring(cl_ok), tostring(cl_err)
        ))
    end
else
    emit("quota_exhaustion: skipped (free_space=" .. tostring(free_now)
        .. " > 4 MiB; pass --quota-test to force)")
end
fs.delete(SCRATCH)
emit("")

----------------------------------------------------------------------------
-- 3. Modem channel limits and semantics
----------------------------------------------------------------------------
emit("## 3. Modems")
local modems = {}
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "modem" then
        modems[#modems + 1] = name
    end
end
table.sort(modems)

local created_temp_modem = false
if #modems == 0 and periphemu and periphemu.create then
    local ok = pcall(periphemu.create, "top", "modem")
    if ok and peripheral.getType("top") == "modem" then
        modems[1] = "top"
        created_temp_modem = true
    end
end

if #modems == 0 then
    emit("modems_found: none (attach a wired or wireless modem to probe)")
else
    emit("modems_found: " .. table.concat(modems, ", ")
        .. (created_temp_modem and " (created via periphemu)" or ""))
    local m1 = peripheral.wrap(modems[1])
    m1.closeAll()
    emit("modem[1]_name: " .. modems[1] .. " isWireless=" .. tostring(m1.isWireless()))

    local opened = 0
    local limit_err = nil
    for ch = 0, 200 do
        local ok, err = pcall(m1.open, ch)
        if not ok then
            limit_err = err
            break
        end
        opened = opened + 1
    end
    emit("modem_max_open_channels: " .. tostring(opened) .. " err=" .. tostring(limit_err))
    m1.closeAll()

    emit("modem_open_neg1: " .. fmt_pcall(pcall(m1.open, -1)))
    emit("modem_open_65536: " .. fmt_pcall(pcall(m1.open, 65536)))

    -- Self-receive test
    m1.open(42)
    m1.transmit(42, 43, "self-ping")
    local tid = os.startTimer(0.15)
    local self_heard = false
    while true do
        local ev, p1, p2 = os.pullEventRaw()
        if ev == "modem_message" and p1 == modems[1] and p2 == 42 then
            self_heard = true
            break
        elseif ev == "timer" and p1 == tid then
            break
        end
    end
    emit("modem_self_receive: " .. tostring(self_heard))
    m1.closeAll()

    -- If 2+ modems are attached, test inter-modem delivery & distance field
    if #modems >= 2 then
        local m2 = peripheral.wrap(modems[2])
        m2.closeAll()
        m2.open(44)
        m1.transmit(44, 45, "peer-ping")
        local tid2 = os.startTimer(0.2)
        local heard = "none"
        while true do
            local ev, side, ch, reply, msg, dist = os.pullEventRaw()
            if ev == "modem_message" and side == modems[2] and ch == 44 then
                heard = string.format(
                    "side=%s ch=%s reply=%s msg=%s dist=%s(%s)",
                    tostring(side), tostring(ch), tostring(reply),
                    tostring(msg), tostring(dist), type(dist)
                )
                break
            elseif ev == "timer" and side == tid2 then
                break
            end
        end
        emit("modem_peer_delivery (" .. modems[1] .. " -> " .. modems[2] .. "): " .. heard)
        m2.closeAll()
    else
        emit("modem_peer_delivery: skipped (only 1 modem attached)")
    end

    if created_temp_modem and periphemu and periphemu.remove then
        pcall(periphemu.remove, "top")
    end
end
emit("")

----------------------------------------------------------------------------
-- 4. Terminal & Monitor sizes
----------------------------------------------------------------------------
emit("## 4. Terminal and Monitors")
local tw, th = term.getSize()
local pr, pg, pb = term.getPaletteColor(colors.white)
emit(string.format(
    "computer_term: size=%dx%d subpx=%dx%d isColor=%s blit=%s white_rgb=%.2f,%.2f,%.2f",
    tw, th, tw * 2, th * 3, tostring(term.isColor()), tostring(type(term.blit)),
    pr or -1, pg or -1, pb or -1
))

local monitors = {}
for _, name in ipairs(peripheral.getNames()) do
    if peripheral.getType(name) == "monitor" then
        monitors[#monitors + 1] = name
    end
end
table.sort(monitors)
if #monitors == 0 then
    emit("monitors_found: none (attach a monitor in-game to measure scaled sizes)")
else
    for _, name in ipairs(monitors) do
        local mon = peripheral.wrap(name)
        emit("monitor[" .. name .. "]: isColor=" .. tostring(mon.isColor()))
        for _, sc in ipairs({ 0.5, 1, 2, 3, 4, 5 }) do
            mon.setTextScale(sc)
            local mw, mh = mon.getSize()
            emit(string.format(
                "  scale=%.1f -> %dx%d chars (2x3 subpx: %dx%d)",
                sc, mw, mh, mw * 2, mh * 3
            ))
        end
        mon.setTextScale(1)
    end
end
emit("")

----------------------------------------------------------------------------
-- 5. Teletext characters (128..159)
----------------------------------------------------------------------------
emit("## 5. Teletext Characters (128..159)")
local tchars = {}
for code = 128, 159 do
    tchars[#tchars + 1] = string.char(code)
end
local tstr = table.concat(tchars)
local tb_ok, tb_err = pcall(term.blit, tstr, string.rep("0", #tstr), string.rep("f", #tstr))
emit(string.format(
    "teletext_blit_128_159: count=%d ok=%s err=%s",
    #tstr, tostring(tb_ok), tostring(tb_err)
))
emit("")

----------------------------------------------------------------------------
-- 6. Event queue behaviour
----------------------------------------------------------------------------
emit("## 6. Event Queue")
-- 6a. FIFO ordering
os.queueEvent("zx_fifo", 1)
os.queueEvent("zx_fifo", 2)
os.queueEvent("zx_fifo", 3)
local fifo = {}
for _ = 1, 32 do
    local ev, v = os.pullEventRaw()
    if ev == "zx_fifo" then
        fifo[#fifo + 1] = tostring(v)
        if #fifo == 3 then
            break
        end
    end
end
emit("fifo_order: " .. table.concat(fifo, ","))

-- 6b. Queue depth cap (queue 512 + sentinel, pull with timer fallback)
local QN = 512
for i = 1, QN do
    os.queueEvent("zx_q", i)
end
os.queueEvent("zx_q_end")
local qtid = os.startTimer(0.25)
local qcount, qfirst, qlast, qend = 0, nil, nil, false
while true do
    local ev, v = os.pullEventRaw()
    if ev == "zx_q" then
        qcount = qcount + 1
        if not qfirst then
            qfirst = v
        end
        qlast = v
    elseif ev == "zx_q_end" then
        qend = true
        break
    elseif ev == "timer" and v == qtid then
        break
    end
end
emit(string.format(
    "queue_depth_512: received=%d first=%s last=%s sentinel_received=%s",
    qcount, tostring(qfirst), tostring(qlast), tostring(qend)
))

-- 6c. Timer(0) vs queued event ordering
local t0id = os.startTimer(0)
os.queueEvent("zx_after_t0")
local order = {}
local guard = os.startTimer(0.25)
while #order < 2 do
    local ev, v = os.pullEventRaw()
    if ev == "timer" and v == t0id then
        order[#order + 1] = "timer(0)"
    elseif ev == "zx_after_t0" then
        order[#order + 1] = "queued"
    elseif ev == "timer" and v == guard then
        order[#order + 1] = "timeout"
        break
    end
end
emit("timer0_vs_queue: " .. table.concat(order, " -> "))

-- Save report
local out_path = "/ccapi-probe-result.txt"
local oh = fs.open(out_path, "w")
if oh then
    oh.write(table.concat(lines, "\n") .. "\n")
    oh.close()
    print("Saved report to " .. out_path)
end

if fs.isDir("/zenix") then
    os.shutdown()
end
