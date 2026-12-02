-- tests/unit/core/log_test.lua - unit tests for kernel/core/log.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local log = require("kernel.core.log")

local T = {}

local function with_mock(fn)
    local m = mock.new({ epoch_ms = 1000 })
    platform.set(m)
    local ok, err = pcall(fn, m)
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_mock(function()
        local ok, err = log.selftest()
        assert(ok, tostring(err))
    end)
end

function T.ring_buffer_wraps_and_tracks_drops()
    with_mock(function(m)
        log.init({ capacity = 3, level = log.DEBUG })
        log.info("boot", "m1")
        m.mock.advance(10)
        log.warn("boot", "m2")
        m.mock.advance(10)
        log.err("boot", "m3")
        m.mock.advance(10)
        log.info("boot", "m4")

        local entries = log.read()
        assert(#entries == 3)
        assert(entries[1].seq == 2 and entries[1].msg == "m2" and entries[1].ts_ms == 1010)
        assert(entries[2].seq == 3 and entries[2].msg == "m3" and entries[2].ts_ms == 1020)
        assert(entries[3].seq == 4 and entries[3].msg == "m4" and entries[3].ts_ms == 1030)

        local st = log.stats()
        assert(st.capacity == 3 and st.count == 3 and st.dropped == 1 and st.next_seq == 5)

        -- Incremental read using since_seq
        local tail = log.read(2, 1)
        assert(#tail == 1 and tail[1].seq == 3)
    end)
end

function T.level_filter_and_console_mirroring()
    with_mock(function(m)
        log.init({ capacity = 16, level = log.WARN, console_level = log.ERR })
        assert(log.info("vfs", "ignored") == nil)
        assert(log.warn("vfs", "warned") ~= nil)
        assert(log.err("vfs", "boom") ~= nil)

        local entries = log.read()
        assert(#entries == 2)
        assert(entries[1].level == log.WARN and entries[2].level == log.ERR)

        local con = m.mock.console_text()
        assert(not con:find("warned", 1, true), "WARN must not mirror when console_level=ERR")
        assert(con:find("<ERR> vfs: boom", 1, true), "ERR must mirror to console")
    end)
end

function T.message_truncation_and_clear()
    with_mock(function()
        log.init({ capacity = 8, level = log.INFO })
        local long_msg = string.rep("x", log.MAX_MSG_LEN + 50)
        local e = log.info("mem", long_msg)
        assert(#e.msg == log.MAX_MSG_LEN, "message must be truncated to MAX_MSG_LEN")
        local seq_before = e.seq
        log.clear()
        assert(#log.read() == 0)
        local e2 = log.info("mem", "after")
        assert(e2.seq == seq_before + 1, "seq must stay monotonic across clear()")
    end)
end

return T
