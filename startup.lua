-- startup.lua - Zenix-CC bootstrap entry point.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Executed by the CC:Tweaked BIOS on computer startup. Loads kernel/boot.lua
-- and hands control to the kernel initialization routine.

local boot = require("kernel.boot")

local ok, err = boot.init()
if not ok then
    print("Zenix-CC: boot failed (" .. tostring(err) .. ")")
end
