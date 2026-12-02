-- tests/unit/core/errno_test.lua - unit tests for kernel/core/errno.lua.
-- SPDX-License-Identifier: GPL-3.0-or-later
-- Spec: POSIX.1-2024, Base Definitions, <errno.h>.

local errno = require("kernel.core.errno")

local T = {}

function T.selftest_passes()
    local ok, err = errno.selftest()
    assert(ok, tostring(err))
end

function T.all_platform_shim_reasons_map()
    -- docs/decisions/0002-platform-shim-interface.md symbolic reasons
    local syms = {
        "ENOENT", "EEXIST", "EISDIR", "ENOTDIR", "ENOSPC",
        "EBADF", "EINVAL", "EMFILE", "EACCES", "EIO", "EBUSY",
    }
    for _, sym in ipairs(syms) do
        local code = errno.from_name(sym)
        assert(type(code) == "number" and code > 0, "missing code for " .. sym)
        assert(errno.name(code) == sym, "name mismatch for " .. sym)
        assert(errno.is_valid(code) == true)
        assert(errno.strerror(code) ~= "Unknown error", "missing strerror for " .. sym)
    end
end

function T.posix_aliases_and_distinct_codes()
    -- POSIX.1-2024 allows EWOULDBLOCK == EAGAIN and ENOTSUP == EOPNOTSUPP.
    assert(errno.EWOULDBLOCK == errno.EAGAIN)
    assert(errno.ENOTSUP == errno.EOPNOTSUPP)

    local seen = {}
    for k, v in pairs(errno) do
        if type(v) == "number" and k ~= "EWOULDBLOCK" and k ~= "ENOTSUP" then
            assert(v > 0 and v % 1 == 0, k .. " must be positive integer")
            assert(seen[v] == nil,
                "duplicate errno " .. tostring(v) .. ": " .. k .. "/" .. tostring(seen[v]))
            seen[v] = k
        end
    end
end

function T.unknown_codes_handled_cleanly()
    assert(errno.from_name("EBOGUS") == nil)
    assert(errno.from_name(123) == nil)
    assert(errno.name(99999) == nil)
    assert(errno.is_valid(99999) == false)
    assert(errno.strerror(99999) == "Unknown error")
end

return T
