-- kernel/platform/init.lua - active platform backend registry.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- The only way the rest of the kernel reaches CC APIs is `platform.get()`.
-- Interface: docs/decisions/0002-platform-shim-interface.md.

local M = {}

local current = nil

--- Initialize the registry (no-op; present for the module convention).
-- @return boolean ok Always true.
function M.init()
    return true
end

--- Select the backend (for example a mock instance).
-- @param backend table A table implementing the platform interface.
function M.set(backend)
    current = backend
end

--- Forget the selected backend; the next get() loads the real one.
function M.reset()
    current = nil
end

--- Get the active backend, loading the real CC backend on first use.
-- @return table backend
function M.get()
    if current == nil then
        current = require("kernel.platform.cc")
    end
    return current
end

--- Self-test: set/get/reset round trip.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local saved = current
    local marker = {}
    M.set(marker)
    local ok = M.get() == marker
    current = saved
    if not ok then
        return false, "set/get mismatch"
    end
    return true
end

return M
