-- tests/unit/bench/teletext_fb_test.lua - unit tests for M0-07 teletext framebuffer spike.
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local fb = require("tests.bench.teletext_fb")

local T = {}

local function make_mock_display(w, h)
    local d = {
        w = w,
        h = h,
        rows = {},
        palette = {},
        blit_count = 0,
        cx = 1,
        cy = 1,
    }
    function d.getSize()
        return d.w, d.h
    end
    function d.setCursorPos(x, y)
        d.cx, d.cy = x, y
    end
    function d.blit(ch, fg, bg)
        assert(#ch == d.w and #fg == d.w and #bg == d.w, "blit length mismatch")
        d.rows[d.cy] = { ch = ch, fg = fg, bg = bg }
        d.blit_count = d.blit_count + 1
    end
    function d.setPaletteColor(col, r, g, b)
        d.palette[col] = { r, g, b }
    end
    function d.getPaletteColor(col)
        local p = d.palette[col] or { 0, 0, 0 }
        return p[1], p[2], p[3]
    end
    return d
end

local function hex_to_idx(c)
    return tonumber(c, 16)
end

-- Decode a single teletext cell back to its 6 sub-pixel palette indices.
local function decode_cell(ch, fg, bg)
    local code = string.byte(ch)
    assert(code >= 128 and code <= 159, "teletext char out of range: " .. tostring(code))
    local mask = code - 128
    local f = hex_to_idx(fg)
    local b = hex_to_idx(bg)
    local function bit(k)
        return (bit32.band(mask, bit32.lshift(1, k)) ~= 0) and f or b
    end
    -- Bottom-right (p5) is always background in CC:Tweaked teletext glyphs.
    return bit(0), bit(1), bit(2), bit(3), bit(4), b
end

function T.selftest_passes()
    local ok, err = fb.selftest()
    assert(ok, tostring(err))
end

function T.all_64_two_color_patterns_roundtrip()
    local c0, c1 = 2, 14
    for pat = 0, 63 do
        local p = {}
        for k = 0, 5 do
            p[k] = (bit32.band(pat, bit32.lshift(1, k)) ~= 0) and c1 or c0
        end
        local ch, fg, bg = fb.encode_cell(p[0], p[1], p[2], p[3], p[4], p[5])
        local d0, d1, d2, d3, d4, d5 = decode_cell(ch, fg, bg)
        assert(d0 == p[0] and d1 == p[1] and d2 == p[2]
            and d3 == p[3] and d4 == p[4] and d5 == p[5],
            "pattern " .. tostring(pat) .. " mismatch")
    end
end

function T.gradient_and_clipped_rect()
    local disp = make_mock_display(10, 6)
    local buf = fb.new(disp)
    assert(buf.w_px == 20 and buf.h_px == 18)
    fb.draw_gradient(buf)
    -- Corner (0,0) should be index 0; opposite corner (19,17) should be index 15.
    assert(buf.px[1] == 0, "top-left must be 0")
    assert(buf.px[20 * 18] == 15, "bottom-right must be 15")
    local rows = fb.flush(buf, false)
    assert(rows == 6 and disp.blit_count == 6)

    -- Dirty-only flush with no changes blits 0 rows.
    assert(fb.flush(buf, true) == 0)

    -- Clipped fill_rect marks only touched character rows dirty.
    fb.fill_rect(buf, -2, 0, 4, 3, 15)
    local dirty_rows = fb.flush(buf, true)
    assert(dirty_rows == 1, "expected 1 dirty row, got " .. tostring(dirty_rows))
end

function T.moving_rect_benchmark_runs_on_mock()
    local m = mock.new()
    platform.set(m)
    local disp = make_mock_display(16, 10)
    local r_full = fb.bench_moving_rect(disp, { frames = 10, dirty_only = false, yield = true })
    local r_dirty = fb.bench_moving_rect(disp, { frames = 10, dirty_only = true, yield = true })
    platform.reset()

    assert(r_full.rows_blitted == 100, "full redraw should blit 10*10 rows")
    assert(r_dirty.rows_blitted < r_full.rows_blitted,
        "dirty_rows should blit fewer rows than full_redraw")
end

return T
