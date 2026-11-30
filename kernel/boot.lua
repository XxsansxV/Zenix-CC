-- kernel/boot.lua - Zenix-CC kernel bootstrap and module loader.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Owns the kernel module loading order and early boot entry point.
-- Platform checks, logging, VFS, scheduler, and init bring-up will be
-- wired here in milestone M1 (see ARCHITECTURE.md section 2 and ROADMAP.md).

local M = {}

M.OS_NAME = "Zenix-CC"
M.VERSION = "0.0.1-dev"

--- Initialize the Zenix-CC kernel.
-- Minimal M0 skeleton entry point; prints the kernel boot banner.
-- @param opts table|nil Optional boot options table (unused in M0).
-- @return boolean ok True on successful initialization.
-- @return number|nil err Errno constant on failure (nil on success).
-- Spec: DESIGN.md section 10 (Boot sequence).
function M.init(opts)
    local _ = opts
    print(M.OS_NAME .. " " .. M.VERSION .. " booting...")
    return true
end

--- Run self-tests for the kernel bootstrap module.
-- @return boolean ok True if all self-tests pass.
-- @return string|nil msg Failure reason if ok is false.
-- Spec: ARCHITECTURE.md section 9 (Error handling and logging).
function M.selftest()
    if type(M.OS_NAME) ~= "string" or M.OS_NAME == "" then
        return false, "invalid OS_NAME"
    end
    if type(M.VERSION) ~= "string" or M.VERSION == "" then
        return false, "invalid VERSION"
    end
    return true
end

return M
