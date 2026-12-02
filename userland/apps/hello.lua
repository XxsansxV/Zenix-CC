-- userland/apps/hello.lua - Milestone M1 native "hello" userland program.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Runs inside the native process sandbox (exposing only `posix`).
-- Prints a greeting, sleeps 200 ms via nanosleep(), and exits with code 0.

local pid = posix.getpid()
local ppid = posix.getppid()
local sleep_ns = tonumber(arg[1]) or 200000000

posix.write(1, "hello from Zenix-CC (pid=" .. tostring(pid)
    .. ", ppid=" .. tostring(ppid) .. ")\n")

local r, err = posix.nanosleep(0, sleep_ns)
if r ~= 0 then
    posix.write(2, "hello: nanosleep failed (errno=" .. tostring(err) .. ")\n")
    posix._exit(1)
end

posix.write(1, "hello: awake, exiting 0\n")
posix._exit(0)
