-- tests/bench/modem_bench.lua - M0-08 spike: modem size limits, latency, throughput, loss.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Measures wired and wireless modem behaviour through kernel/platform/ (no direct CC
-- globals). Supports two topologies:
--   1. `run_self_bench(tx, rx, opts)`: two modems on one computer (wired cable or
--      wireless, or CraftOS-PC periphemu / mock.lua).
--   2. `run_responder(side)` + `run_sender(side)`: two computers over wired or wireless
--      modems (real-game multi-computer latency, range, and loss measurement).
--
-- Budget: every loop is bounded by explicit frame counts or timeouts and yields via
-- platform.pull()/platform.queue() so long runs never trip CC:Tweaked's yield limit.
-- Spec: DESIGN.md section 7 (Networking), ROADMAP.md M0-08.

local platform = require("kernel.platform")

local M = {}

M.DATA_CH = 4000
M.REPLY_CH = 4001

M.DEFAULT_SIZES = { 64, 512, 1500, 4096, 16384, 65536, 131072, 262144 }

-- Prebuild a 256-byte binary pattern containing all byte values 0..255.
local PATTERN_256
do
    local t = {}
    for i = 0, 255 do
        t[i + 1] = string.char(i)
    end
    PATTERN_256 = table.concat(t)
end

--- Build a deterministic binary-safe payload of exact byte length `n`.
-- @param n number Byte length (>= 0).
-- @return string payload
function M.make_payload(n)
    if n <= 0 then
        return ""
    end
    local reps = math.floor(n / 256)
    local rem = n % 256
    if rem == 0 then
        return string.rep(PATTERN_256, reps)
    end
    return string.rep(PATTERN_256, reps) .. PATTERN_256:sub(1, rem)
end

--- Fast 32-bit FNV-1a-like checksum for verifying binary payload integrity.
-- Samples every byte for <=4 KiB payloads, or head/mid/tail + length for huge ones
-- to keep verification fast inside Cobalt.
-- @param s string
-- @return number hash
function M.checksum(s)
    local len = #s
    local h = 2166136261
    local step = (len > 4096) and math.floor(len / 512) or 1
    for i = 1, len, step do
        h = bit32.bxor(h, string.byte(s, i))
        h = bit32.band(h * 16777619, 0xFFFFFFFF)
    end
    if len > 0 then
        h = bit32.bxor(h, string.byte(s, len))
    end
    return bit32.bxor(h, len)
end

local function wait_message(plat, rx_name, want_ch, timeout_s)
    local tid = plat.start_timer(timeout_s)
    for _ = 1, 4096 do
        local ev, p1, p2, p3, p4, p5 = plat.pull()
        if ev == nil then
            plat.cancel_timer(tid)
            return nil
        end
        if ev == "modem_message" and p1 == rx_name and p2 == want_ch then
            plat.cancel_timer(tid)
            return p4, p5, p3
        end
        if ev == "timer" and p1 == tid then
            return nil
        end
    end
    plat.cancel_timer(tid)
    return nil
end

local function drain_messages(plat, rx_name, want_ch, expected, timeout_s)
    local tid = plat.start_timer(timeout_s)
    local count = 0
    local bytes = 0
    local last_dist = nil
    for _ = 1, expected + 1024 do
        if count >= expected then
            break
        end
        local ev, p1, p2, _, p4, p5 = plat.pull()
        if ev == nil then
            break
        end
        if ev == "modem_message" and p1 == rx_name and p2 == want_ch then
            count = count + 1
            if type(p4) == "string" then
                bytes = bytes + #p4
            elseif type(p4) == "table" and type(p4.data) == "string" then
                bytes = bytes + #p4.data
            end
            last_dist = p5
        elseif ev == "timer" and p1 == tid then
            break
        end
    end
    plat.cancel_timer(tid)
    return count, bytes, last_dist
end

local function yield_once(plat)
    plat.queue("zx_modem_yield")
    for _ = 1, 64 do
        local ev = plat.pull()
        if ev == "zx_modem_yield" or ev == nil then
            return
        end
    end
end

----------------------------------------------------------------------------
-- Single-computer 2-modem loopback benchmark (tx_name -> rx_name)
----------------------------------------------------------------------------

--- Run size, latency, and burst/loss probes between two modems on one computer.
-- @param tx_name string Sender modem peripheral name.
-- @param rx_name string Receiver modem peripheral name.
-- @param opts table|nil { sizes, rtt_iters, unpaced_bursts, paced_frames, paced_win }
-- @return table report { tx_name, rx_name, tx_wireless, rx_wireless, distance,
--                        distance_type, sizes, latency, bursts }
function M.run_self_bench(tx_name, rx_name, opts)
    opts = opts or {}
    local plat = platform.get()
    local tx = assert(plat.modem.get(tx_name), "missing tx modem: " .. tostring(tx_name))
    local rx = assert(plat.modem.get(rx_name), "missing rx modem: " .. tostring(rx_name))

    local sizes = opts.sizes or M.DEFAULT_SIZES
    local rtt_iters = opts.rtt_iters or 50
    local unpaced_bursts = opts.unpaced_bursts or { 64, 200, 300 }
    local paced_frames = opts.paced_frames or 400
    local paced_win = opts.paced_win or 32
    local timeout_s = opts.timeout_s or 0.5

    tx.close_all()
    rx.close_all()
    assert(rx.open(M.DATA_CH))

    local report = {
        mode = "self",
        tx_name = tx_name,
        rx_name = rx_name,
        tx_wireless = tx.is_wireless(),
        rx_wireless = rx.is_wireless(),
        distance = nil,
        distance_type = "nil",
        sizes = {},
        latency = {},
        bursts = {},
    }

    -- 1. Message size & binary integrity probe
    for _, sz in ipairs(sizes) do
        local payload = M.make_payload(sz)
        local csum = M.checksum(payload)
        local ok_tx, tx_err = tx.transmit(M.DATA_CH, M.REPLY_CH, payload)
        local rx_ok, bin_ok, dist = false, false, nil
        if ok_tx then
            local msg, d = wait_message(plat, rx_name, M.DATA_CH, timeout_s)
            if msg ~= nil then
                rx_ok = true
                dist = d
                bin_ok = (type(msg) == "string" and #msg == sz and M.checksum(msg) == csum)
                if report.distance == nil and d ~= nil then
                    report.distance = d
                    report.distance_type = type(d)
                end
            end
        end
        report.sizes[#report.sizes + 1] = {
            bytes = sz,
            tx_ok = ok_tx == true,
            tx_err = tx_err,
            rx_ok = rx_ok,
            binary_ok = bin_ok,
            distance = dist,
        }
        yield_once(plat)
    end

    -- 2. One-way delivery latency probe (64 B and 1500 B Ethernet MTU)
    for _, sz in ipairs({ 64, 1500 }) do
        local payload = M.make_payload(sz)
        local min_ms, max_ms, sum_ms, ok_cnt = nil, 0, 0, 0
        for _ = 1, rtt_iters do
            local t0 = plat.epoch_ms()
            tx.transmit(M.DATA_CH, M.REPLY_CH, payload)
            local msg = wait_message(plat, rx_name, M.DATA_CH, timeout_s)
            local dt = plat.epoch_ms() - t0
            if msg ~= nil then
                ok_cnt = ok_cnt + 1
                sum_ms = sum_ms + dt
                if min_ms == nil or dt < min_ms then min_ms = dt end
                if dt > max_ms then max_ms = dt end
            end
        end
        report.latency[#report.latency + 1] = {
            bytes = sz,
            iters = rtt_iters,
            received = ok_cnt,
            min_ms = min_ms or -1,
            avg_ms = (ok_cnt > 0) and (sum_ms / ok_cnt) or -1,
            max_ms = max_ms,
        }
    end

    -- 3. Unpaced burst loss probe (1500 B Ethernet MTU)
    local mtu_payload = M.make_payload(1500)
    for _, count in ipairs(unpaced_bursts) do
        local t0 = plat.epoch_ms()
        for _ = 1, count do
            tx.transmit(M.DATA_CH, M.REPLY_CH, mtu_payload)
        end
        local got, got_bytes = drain_messages(plat, rx_name, M.DATA_CH, count, timeout_s)
        local dt = plat.epoch_ms() - t0
        local loss_pct = ((count - got) * 100) / count
        local fps = (dt > 0) and (got * 1000 / dt) or 0
        local kib_s = (dt > 0) and ((got_bytes / 1024) * 1000 / dt) or 0
        report.bursts[#report.bursts + 1] = {
            label = "unpaced_" .. tostring(count),
            sent = count,
            received = got,
            loss_pct = loss_pct,
            elapsed_ms = dt,
            fps = fps,
            kib_s = kib_s,
        }
        yield_once(plat)
    end

    -- 4. Paced windowed burst throughput probe (1500 B Ethernet MTU)
    do
        local t0 = plat.epoch_ms()
        local sent, got, got_bytes = 0, 0, 0
        while sent < paced_frames do
            local batch = math.min(paced_win, paced_frames - sent)
            for _ = 1, batch do
                tx.transmit(M.DATA_CH, M.REPLY_CH, mtu_payload)
            end
            sent = sent + batch
            local g, b = drain_messages(plat, rx_name, M.DATA_CH, batch, timeout_s)
            got = got + g
            got_bytes = got_bytes + b
        end
        local dt = plat.epoch_ms() - t0
        local loss_pct = ((sent - got) * 100) / sent
        local fps = (dt > 0) and (got * 1000 / dt) or 0
        local kib_s = (dt > 0) and ((got_bytes / 1024) * 1000 / dt) or 0
        report.bursts[#report.bursts + 1] = {
            label = string.format("paced_%d_w%d", paced_frames, paced_win),
            sent = sent,
            received = got,
            loss_pct = loss_pct,
            elapsed_ms = dt,
            fps = fps,
            kib_s = kib_s,
        }
    end

    rx.close_all()
    tx.close_all()
    return report
end

----------------------------------------------------------------------------
-- Two-computer responder & sender (for real-game wired/wireless testing)
----------------------------------------------------------------------------

--- Responder loop (run on Computer B). Stops on "quit" command or max_events.
-- @param modem_name string Attached modem side/name.
-- @param opts table|nil { max_events = 50000 }
function M.run_responder(modem_name, opts)
    opts = opts or {}
    local plat = platform.get()
    local m = assert(plat.modem.get(modem_name), "missing modem: " .. tostring(modem_name))
    m.close_all()
    assert(m.open(M.DATA_CH))

    local max_events = opts.max_events or 50000
    local burst_rx, burst_bytes = 0, 0

    for _ = 1, max_events do
        local ev, side, ch, reply, msg = plat.pull()
        if ev == nil then
            break
        end
        if ev == "modem_message" and side == modem_name and ch == M.DATA_CH
            and type(msg) == "table" then
            local cmd = msg.cmd
            if cmd == "echo" then
                local data = msg.data or ""
                m.transmit(reply, M.DATA_CH, {
                    cmd = "echo_ack",
                    seq = msg.seq,
                    len = #data,
                    csum = M.checksum(data),
                })
            elseif cmd == "burst_start" then
                burst_rx = 0
                burst_bytes = 0
                m.transmit(reply, M.DATA_CH, { cmd = "burst_ready" })
            elseif cmd == "burst_data" then
                burst_rx = burst_rx + 1
                if type(msg.data) == "string" then
                    burst_bytes = burst_bytes + #msg.data
                end
            elseif cmd == "burst_end" then
                m.transmit(reply, M.DATA_CH, {
                    cmd = "burst_stats",
                    rx_count = burst_rx,
                    rx_bytes = burst_bytes,
                })
            elseif cmd == "quit" then
                m.transmit(reply, M.DATA_CH, { cmd = "bye" })
                break
            end
        end
    end

    m.close_all()
    return true
end

--- Sender benchmark against a remote responder on Computer B.
-- @param modem_name string Attached modem side/name.
-- @param opts table|nil { sizes, rtt_iters, unpaced_bursts, paced_frames, paced_win }
-- @return table report
function M.run_sender(modem_name, opts)
    opts = opts or {}
    local plat = platform.get()
    local m = assert(plat.modem.get(modem_name), "missing modem: " .. tostring(modem_name))
    local sizes = opts.sizes or M.DEFAULT_SIZES
    local rtt_iters = opts.rtt_iters or 50
    local unpaced_bursts = opts.unpaced_bursts or { 64, 200, 300 }
    local paced_frames = opts.paced_frames or 400
    local paced_win = opts.paced_win or 32
    local timeout_s = opts.timeout_s or 1.0

    m.close_all()
    assert(m.open(M.REPLY_CH))

    local report = {
        mode = "two_computer",
        tx_name = modem_name,
        rx_name = "remote",
        tx_wireless = m.is_wireless(),
        rx_wireless = m.is_wireless(),
        distance = nil,
        distance_type = "nil",
        sizes = {},
        latency = {},
        bursts = {},
    }

    -- 1. Size & binary integrity probe
    for i, sz in ipairs(sizes) do
        local payload = M.make_payload(sz)
        local csum = M.checksum(payload)
        local ok_tx, tx_err = m.transmit(M.DATA_CH, M.REPLY_CH, {
            cmd = "echo",
            seq = i,
            data = payload,
        })
        local rx_ok, bin_ok, dist = false, false, nil
        if ok_tx then
            local msg, d = wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
            if type(msg) == "table" and msg.cmd == "echo_ack" and msg.seq == i then
                rx_ok = true
                dist = d
                bin_ok = (msg.len == sz and msg.csum == csum)
                if report.distance == nil and d ~= nil then
                    report.distance = d
                    report.distance_type = type(d)
                end
            end
        end
        report.sizes[#report.sizes + 1] = {
            bytes = sz,
            tx_ok = ok_tx == true,
            tx_err = tx_err,
            rx_ok = rx_ok,
            binary_ok = bin_ok,
            distance = dist,
        }
        yield_once(plat)
    end

    -- 2. Round-trip latency (RTT) probe (64 B and 1500 B)
    for _, sz in ipairs({ 64, 1500 }) do
        local payload = M.make_payload(sz)
        local min_ms, max_ms, sum_ms, ok_cnt = nil, 0, 0, 0
        for i = 1, rtt_iters do
            local t0 = plat.epoch_ms()
            m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "echo", seq = i, data = payload })
            local msg = wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
            local dt = plat.epoch_ms() - t0
            if type(msg) == "table" and msg.cmd == "echo_ack" and msg.seq == i then
                ok_cnt = ok_cnt + 1
                sum_ms = sum_ms + dt
                if min_ms == nil or dt < min_ms then min_ms = dt end
                if dt > max_ms then max_ms = dt end
            end
        end
        report.latency[#report.latency + 1] = {
            bytes = sz,
            iters = rtt_iters,
            received = ok_cnt,
            min_ms = min_ms or -1,
            avg_ms = (ok_cnt > 0) and (sum_ms / ok_cnt) or -1,
            max_ms = max_ms,
        }
    end

    -- 3. Unpaced bursts (1500 B MTU)
    local mtu_payload = M.make_payload(1500)
    for _, count in ipairs(unpaced_bursts) do
        m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "burst_start" })
        wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
        local t0 = plat.epoch_ms()
        for i = 1, count do
            m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "burst_data", seq = i, data = mtu_payload })
        end
        m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "burst_end" })
        local stats = wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
        local dt = plat.epoch_ms() - t0
        local got = (type(stats) == "table" and stats.rx_count) or 0
        local got_bytes = (type(stats) == "table" and stats.rx_bytes) or 0
        report.bursts[#report.bursts + 1] = {
            label = "unpaced_" .. tostring(count),
            sent = count,
            received = got,
            loss_pct = ((count - got) * 100) / count,
            elapsed_ms = dt,
            fps = (dt > 0) and (got * 1000 / dt) or 0,
            kib_s = (dt > 0) and ((got_bytes / 1024) * 1000 / dt) or 0,
        }
        yield_once(plat)
    end

    -- 4. Paced windowed burst (1500 B MTU)
    do
        m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "burst_start" })
        wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
        local t0 = plat.epoch_ms()
        local sent = 0
        while sent < paced_frames do
            local batch = math.min(paced_win, paced_frames - sent)
            for i = 1, batch do
                m.transmit(M.DATA_CH, M.REPLY_CH, {
                    cmd = "burst_data",
                    seq = sent + i,
                    data = mtu_payload,
                })
            end
            sent = sent + batch
            -- Wait for responder echo checkpoint so its 256-event queue never overflows.
            m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "echo", seq = sent, data = "" })
            wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
        end
        m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "burst_end" })
        local stats = wait_message(plat, modem_name, M.REPLY_CH, timeout_s)
        local dt = plat.epoch_ms() - t0
        local got = (type(stats) == "table" and stats.rx_count) or 0
        local got_bytes = (type(stats) == "table" and stats.rx_bytes) or 0
        report.bursts[#report.bursts + 1] = {
            label = string.format("paced_%d_w%d", paced_frames, paced_win),
            sent = sent,
            received = got,
            loss_pct = ((sent - got) * 100) / sent,
            elapsed_ms = dt,
            fps = (dt > 0) and (got * 1000 / dt) or 0,
            kib_s = (dt > 0) and ((got_bytes / 1024) * 1000 / dt) or 0,
        }
    end

    m.transmit(M.DATA_CH, M.REPLY_CH, { cmd = "quit" })
    wait_message(plat, modem_name, M.REPLY_CH, 0.5)
    m.close_all()
    return report
end

--- Format a benchmark report as Markdown lines.
-- @param report table
-- @param host_info string|nil
-- @return table lines
function M.format_report(report, host_info)
    local lines = {}
    local function add(s) lines[#lines + 1] = s end
    add("# Zenix-CC M0-08 Modem Throughput Benchmark")
    add("Host: " .. tostring(host_info or "unknown"))
    add(string.format(
        "Mode: %s | TX: %s (wireless=%s) -> RX: %s | distance=%s (%s)",
        report.mode, report.tx_name, tostring(report.tx_wireless),
        report.rx_name, tostring(report.distance), tostring(report.distance_type)
    ))
    add("")
    add("## 1. Message Size & Binary Integrity")
    add("| Bytes | TX OK | RX OK | Binary OK | Distance | Error |")
    add("|---:|---|---|---|---|---|")
    for _, s in ipairs(report.sizes) do
        add(string.format(
            "| %d | %s | %s | %s | %s | %s |",
            s.bytes, tostring(s.tx_ok), tostring(s.rx_ok),
            tostring(s.binary_ok), tostring(s.distance), tostring(s.tx_err or "-")
        ))
    end
    add("")
    add("## 2. Latency")
    add("| Payload (B) | Iters | Received | Min (ms) | Avg (ms) | Max (ms) |")
    add("|---:|---:|---:|---:|---:|---:|")
    for _, l in ipairs(report.latency) do
        add(string.format(
            "| %d | %d | %d | %d | %.2f | %d |",
            l.bytes, l.iters, l.received, l.min_ms, l.avg_ms, l.max_ms
        ))
    end
    add("")
    add("## 3. Burst Throughput & Loss (1500 B Ethernet MTU)")
    add("| Burst | Sent | Received | Loss (%) | Elapsed (ms) | Frames/s | KiB/s |")
    add("|---|---:|---:|---:|---:|---:|---:|")
    for _, b in ipairs(report.bursts) do
        add(string.format(
            "| %s | %d | %d | %.1f%% | %d | %.1f | %.1f |",
            b.label, b.sent, b.received, b.loss_pct, b.elapsed_ms, b.fps, b.kib_s
        ))
    end
    return lines
end

--- Self-test: verify payload/checksum helpers.
function M.selftest()
    local p = M.make_payload(1500)
    if #p ~= 1500 or string.byte(p, 1) ~= 0 or string.byte(p, 256) ~= 255 then
        return false, "make_payload binary pattern mismatch"
    end
    if M.checksum(p) == M.checksum(p .. "x") then
        return false, "checksum collision on different length"
    end
    return true
end

return M
