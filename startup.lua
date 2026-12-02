-- startup.lua - Zenix-CC bootstrap entry point.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Executed by the CC:Tweaked BIOS on computer startup. Loads kernel/boot.lua,
-- initializes the kernel, starts PID 1 (init), and enters the scheduler loop.

local boot = require("kernel.boot")
local platform = require("kernel.platform")
local sched = require("kernel.sched")
local init_proc = require("kernel.proc.init_proc")

local ok, err = boot.init()
if not ok then
    print("Zenix-CC: boot failed (errno=" .. tostring(err) .. ")")
    return
end

-- Locate userland/apps/hello.lua on the root filesystem if present; otherwise
-- fall back to the built-in default hello source in init_proc.
local target = nil
local plat = platform.get()
if plat.fs.exists("/userland/apps/hello.lua") then
    target = "/userland/apps/hello.lua"
elseif plat.fs.exists("/zenix/userland/apps/hello.lua") then
    target = "/zenix/userland/apps/hello.lua"
end

local p1, ierr = init_proc.start({ target = target })
if not p1 then
    print("Zenix-CC: failed to start PID 1 (errno=" .. tostring(ierr) .. ")")
    return
end

sched.run()
