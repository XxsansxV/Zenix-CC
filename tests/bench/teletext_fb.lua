-- tests/bench/teletext_fb.lua - M0-07 spike: 2x3 teletext sub-pixel framebuffer.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Implements a portable 2x3 sub-pixel framebuffer using CC:Tweaked teletext block
-- characters (128..159) and term.blit, targeting any display object exposing
-- { getSize, setCursorPos, blit, setPaletteColor } (computer terminal, monitor, or
-- mock display). Never calls CC globals directly.
--
-- Budget: `bench_moving_rect()` yields via kernel/platform between frames so long
-- runs never trip CC:Tweaked's ~7.1 s yield timeout (docs/ccapi-notes.md §2).
-- Spec: DESIGN.md section 8.1 (Teletext framebuffer backend), ROADMAP.md M0-07.

local platform = require("kernel.platform")

local M = {}

local HEX = {
    [0] = "0", [1] = "1", [2] = "2", [3] = "3",
    [4] = "4", [5] = "5", [6] = "6", [7] = "7",
    [8] = "8", [9] = "9", [10] = "a", [11] = "b",
    [12] = "c", [13] = "d", [14] = "e", [15] = "f",
}

local CHARS = {}
for i = 0, 31 do
    CHARS[i] = string.char(128 + i)
end

-- 16-entry smooth gradient palette (indices 0..15): deep navy -> cyan -> gold -> white.
M.GRADIENT_PALETTE = {
    [0]  = { 0.05, 0.06, 0.14 },
    [1]  = { 0.07, 0.11, 0.24 },
    [2]  = { 0.09, 0.18, 0.36 },
    [3]  = { 0.10, 0.27, 0.48 },
    [4]  = { 0.10, 0.38, 0.56 },
    [5]  = { 0.12, 0.50, 0.60 },
    [6]  = { 0.18, 0.61, 0.56 },
    [7]  = { 0.30, 0.70, 0.48 },
    [8]  = { 0.47, 0.77, 0.40 },
    [9]  = { 0.66, 0.82, 0.35 },
    [10] = { 0.84, 0.82, 0.34 },
    [11] = { 0.94, 0.74, 0.35 },
    [12] = { 0.96, 0.60, 0.36 },
    [13] = { 0.96, 0.48, 0.44 },
    [14] = { 0.98, 0.74, 0.70 },
    [15] = { 0.98, 0.98, 0.98 },
}

--- Encode a 2x3 block of palette indices (0..15) into a teletext cell.
-- Sub-pixel layout:
--   p0 p1   (row 0: bits 0, 1)
--   p2 p3   (row 1: bits 2, 3)
--   p4 p5   (row 2: bits 4, 5 — bottom-right is always background in CC glyphs 128..159)
-- For cells with >2 distinct colors, selects the two most frequent colors (breaking
-- ties by first appearance) and maps remaining pixels to the nearer palette index.
-- @return string ch Single-byte teletext character (128..159).
-- @return string fg Single hex char ("0".."f").
-- @return string bg Single hex char ("0".."f").
function M.encode_cell(p0, p1, p2, p3, p4, p5)
    -- Fast path: uniform cell
    if p0 == p5 and p1 == p5 and p2 == p5 and p3 == p5 and p4 == p5 then
        local h = HEX[p5]
        return CHARS[0], h, h
    end

    -- Find up to 2 dominant colors (most frequent, deterministic tie-break).
    local c1, n1 = p5, 1
    local c2, n2 = nil, 0

    -- Fast 2-color check first (common case for gradients and solid rects).
    local two_only = true
    local ps = { p0, p1, p2, p3, p4 }
    for i = 1, 5 do
        local v = ps[i]
        if v == c1 then
            n1 = n1 + 1
        elseif c2 == nil or v == c2 then
            c2 = v
            n2 = n2 + 1
        else
            two_only = false
            break
        end
    end

    local bg, fg
    if two_only then
        -- p5 is c1, so bg = c1 and fg = c2 needs no inversion!
        bg = c1
        fg = c2 or c1
        local mask = 0
        if p0 == fg then mask = mask + 1 end
        if p1 == fg then mask = mask + 2 end
        if p2 == fg then mask = mask + 4 end
        if p3 == fg then mask = mask + 8 end
        if p4 == fg then mask = mask + 16 end
        return CHARS[mask], HEX[fg], HEX[bg]
    end

    -- General path (>2 distinct colors in a 2x3 cell): count frequencies.
    local counts = {}
    counts[p0] = (counts[p0] or 0) + 1
    counts[p1] = (counts[p1] or 0) + 1
    counts[p2] = (counts[p2] or 0) + 1
    counts[p3] = (counts[p3] or 0) + 1
    counts[p4] = (counts[p4] or 0) + 1
    counts[p5] = (counts[p5] or 0) + 1

    local best1, cnt1 = p5, -1
    local best2, cnt2 = p0, -1
    for col = 0, 15 do
        local cnt = counts[col]
        if cnt then
            if cnt > cnt1 then
                best2, cnt2 = best1, cnt1
                best1, cnt1 = col, cnt
            elseif cnt > cnt2 then
                best2, cnt2 = col, cnt
            end
        end
    end
    bg, fg = best1, best2

    local function is_fg(v)
        if v == fg then return true end
        if v == bg then return false end
        return math.abs(v - fg) < math.abs(v - bg)
    end

    local mask = 0
    if is_fg(p0) then mask = mask + 1 end
    if is_fg(p1) then mask = mask + 2 end
    if is_fg(p2) then mask = mask + 4 end
    if is_fg(p3) then mask = mask + 8 end
    if is_fg(p4) then mask = mask + 16 end
    if is_fg(p5) then
        -- Bottom-right wants fg: invert bits 0..4 and swap fg/bg.
        mask = 31 - mask
        fg, bg = bg, fg
    end
    return CHARS[mask], HEX[fg], HEX[bg]
end

--- Create a new teletext framebuffer bound to a display target.
-- @param target table Object with getSize(), setCursorPos(x, y), blit(t, fg, bg),
--                     optional setPaletteColor(col, r, g, b) and getPaletteColor(col).
-- @return table fb
function M.new(target)
    local w_chars, h_chars = target.getSize()
    local w_px = w_chars * 2
    local h_px = h_chars * 3
    local px = {}
    local total = w_px * h_px
    for i = 1, total do
        px[i] = 0
    end
    local dirty = {}
    for row = 1, h_chars do
        dirty[row] = true
    end
    return {
        target = target,
        w_chars = w_chars,
        h_chars = h_chars,
        w_px = w_px,
        h_px = h_px,
        px = px,
        dirty = dirty,
        row_ch = {},
        row_fg = {},
        row_bg = {},
    }
end

--- Apply the 16-entry gradient palette to the framebuffer's target.
-- @param fb table Framebuffer from M.new().
-- @return table|nil saved Saved RGB entries to pass to restore_palette().
function M.apply_gradient_palette(fb)
    local t = fb.target
    if not t.setPaletteColor then
        return nil
    end
    local saved = nil
    if t.getPaletteColor then
        saved = {}
        for i = 0, 15 do
            local r, g, b = t.getPaletteColor(2 ^ i)
            saved[i] = { r, g, b }
        end
    end
    for i = 0, 15 do
        local rgb = M.GRADIENT_PALETTE[i]
        t.setPaletteColor(2 ^ i, rgb[1], rgb[2], rgb[3])
    end
    return saved
end

--- Restore a previously saved palette.
-- @param fb table Framebuffer from M.new().
-- @param saved table|nil Table returned by apply_gradient_palette().
function M.restore_palette(fb, saved)
    if not saved or not fb.target.setPaletteColor then
        return
    end
    for i = 0, 15 do
        local rgb = saved[i]
        if rgb then
            fb.target.setPaletteColor(2 ^ i, rgb[1], rgb[2], rgb[3])
        end
    end
end

--- Fill the entire framebuffer with a single palette index (0..15).
function M.clear(fb, col)
    local px = fb.px
    local n = fb.w_px * fb.h_px
    for i = 1, n do
        px[i] = col
    end
    local dirty = fb.dirty
    for r = 1, fb.h_chars do
        dirty[r] = true
    end
end

--- Draw a smooth diagonal 16-color gradient across the full sub-pixel grid.
function M.draw_gradient(fb)
    local px = fb.px
    local w, h = fb.w_px, fb.h_px
    local denom = (w - 1) + (h - 1)
    if denom <= 0 then
        denom = 1
    end
    for y = 0, h - 1 do
        local base = y * w + 1
        for x = 0, w - 1 do
            local idx = math.floor(((x + y) * 15) / denom + 0.5)
            if idx < 0 then idx = 0 elseif idx > 15 then idx = 15 end
            px[base + x] = idx
        end
    end
    local dirty = fb.dirty
    for r = 1, fb.h_chars do
        dirty[r] = true
    end
end

--- Restore a rectangular sub-pixel region back to the diagonal gradient.
-- Used for fast moving-rectangle redraws without regenerating the whole screen.
function M.restore_gradient_rect(fb, rx, ry, rw, rh)
    local w, h = fb.w_px, fb.h_px
    local x0 = math.max(0, rx)
    local y0 = math.max(0, ry)
    local x1 = math.min(w - 1, rx + rw - 1)
    local y1 = math.min(h - 1, ry + rh - 1)
    if x0 > x1 or y0 > y1 then
        return
    end
    local denom = (w - 1) + (h - 1)
    if denom <= 0 then
        denom = 1
    end
    local px = fb.px
    for y = y0, y1 do
        local base = y * w + 1
        for x = x0, x1 do
            local idx = math.floor(((x + y) * 15) / denom + 0.5)
            if idx < 0 then idx = 0 elseif idx > 15 then idx = 15 end
            px[base + x] = idx
        end
    end
    local dirty = fb.dirty
    local r0 = math.floor(y0 / 3) + 1
    local r1 = math.floor(y1 / 3) + 1
    for r = r0, r1 do
        dirty[r] = true
    end
end

--- Fill a clipped sub-pixel rectangle with a solid palette index (0..15).
function M.fill_rect(fb, rx, ry, rw, rh, col)
    local w, h = fb.w_px, fb.h_px
    local x0 = math.max(0, rx)
    local y0 = math.max(0, ry)
    local x1 = math.min(w - 1, rx + rw - 1)
    local y1 = math.min(h - 1, ry + rh - 1)
    if x0 > x1 or y0 > y1 then
        return
    end
    local px = fb.px
    for y = y0, y1 do
        local base = y * w + 1
        for x = x0, x1 do
            px[base + x] = col
        end
    end
    local dirty = fb.dirty
    local r0 = math.floor(y0 / 3) + 1
    local r1 = math.floor(y1 / 3) + 1
    for r = r0, r1 do
        dirty[r] = true
    end
end

--- Flush framebuffer rows to the display target via term.blit.
-- @param fb table Framebuffer from M.new().
-- @param dirty_only boolean|nil If true, only flush rows marked dirty.
-- @return number rows_blitted Number of character rows blitted.
function M.flush(fb, dirty_only)
    local t = fb.target
    local px = fb.px
    local w_chars, h_chars = fb.w_chars, fb.h_chars
    local w_px = fb.w_px
    local dirty = fb.dirty
    local row_ch, row_fg, row_bg = fb.row_ch, fb.row_fg, fb.row_bg
    local encode = M.encode_cell
    local concat = table.concat
    local blitted = 0

    for row = 1, h_chars do
        if (not dirty_only) or dirty[row] then
            local y0 = (row - 1) * 3
            local b0 = y0 * w_px + 1
            local b1 = b0 + w_px
            local b2 = b1 + w_px
            for col = 1, w_chars do
                local x0 = (col - 1) * 2
                local ch, fg, bg = encode(
                    px[b0 + x0], px[b0 + x0 + 1],
                    px[b1 + x0], px[b1 + x0 + 1],
                    px[b2 + x0], px[b2 + x0 + 1]
                )
                row_ch[col] = ch
                row_fg[col] = fg
                row_bg[col] = bg
            end
            t.setCursorPos(1, row)
            t.blit(
                concat(row_ch, "", 1, w_chars),
                concat(row_fg, "", 1, w_chars),
                concat(row_bg, "", 1, w_chars)
            )
            dirty[row] = false
            blitted = blitted + 1
        end
    end
    return blitted
end

local function yield_frame(plat)
    plat.queue("zenix_fb_frame")
    for _ = 1, 64 do
        local ev = plat.pull()
        if ev == "zenix_fb_frame" or ev == nil then
            return
        end
    end
end

--- Benchmark drawing a 16-color gradient + bouncing rectangle for `frames` frames.
-- @param target table Display target (term, monitor, or mock).
-- @param opts table|nil { frames = 60, dirty_only = false, yield = true, palette = true }
-- @return table result { w_chars, h_chars, w_px, h_px, frames, mode, rows_blitted,
--                        elapsed_ms, fps, ms_per_frame }
function M.bench_moving_rect(target, opts)
    opts = opts or {}
    local frames = opts.frames or 60
    local dirty_only = opts.dirty_only == true
    local do_yield = opts.yield ~= false
    local use_palette = opts.palette ~= false

    local fb = M.new(target)
    local saved = use_palette and M.apply_gradient_palette(fb) or nil

    local rw = math.max(4, math.floor(fb.w_px / 6))
    local rh = math.max(4, math.floor(fb.h_px / 5))
    local rx, ry = 0, 0
    local vx, vy = 2, 1

    M.draw_gradient(fb)
    local plat = platform.get()
    local total_rows = 0

    local t0 = plat.epoch_ms()
    for frame = 1, frames do
        if dirty_only then
            if frame > 1 then
                M.restore_gradient_rect(fb, rx, ry, rw, rh)
            end
        else
            M.draw_gradient(fb)
        end

        rx = rx + vx
        ry = ry + vy
        if rx < 0 then
            rx = 0
            vx = -vx
        elseif rx + rw > fb.w_px then
            rx = math.max(0, fb.w_px - rw)
            vx = -vx
        end
        if ry < 0 then
            ry = 0
            vy = -vy
        elseif ry + rh > fb.h_px then
            ry = math.max(0, fb.h_px - rh)
            vy = -vy
        end

        M.fill_rect(fb, rx, ry, rw, rh, 15)
        total_rows = total_rows + M.flush(fb, dirty_only)

        if do_yield then
            yield_frame(plat)
        end
    end
    local elapsed_ms = plat.epoch_ms() - t0

    if saved then
        M.restore_palette(fb, saved)
    end

    local fps = (elapsed_ms > 0) and (frames * 1000 / elapsed_ms) or 0
    local ms_per_frame = (frames > 0) and (elapsed_ms / frames) or 0
    return {
        w_chars = fb.w_chars,
        h_chars = fb.h_chars,
        w_px = fb.w_px,
        h_px = fb.h_px,
        frames = frames,
        mode = dirty_only and "dirty_rows" or "full_redraw",
        rows_blitted = total_rows,
        elapsed_ms = elapsed_ms,
        fps = fps,
        ms_per_frame = ms_per_frame,
    }
end

--- Self-test: verify uniform & mixed teletext cell encoding.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local ch, fg, bg = M.encode_cell(3, 3, 3, 3, 3, 3)
    if ch ~= string.char(128) or fg ~= "3" or bg ~= "3" then
        return false, "uniform cell mismatch"
    end
    -- Bottom-right differs -> must invert mask and swap fg/bg
    local ch2, fg2, bg2 = M.encode_cell(0, 0, 0, 0, 0, 15)
    if ch2 ~= string.char(128 + 31) or fg2 ~= "0" or bg2 ~= "f" then
        return false, "inverted cell mismatch"
    end
    return true
end

return M
