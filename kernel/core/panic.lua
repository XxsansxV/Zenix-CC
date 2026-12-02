-- kernel/core/panic.lua - kernel panic handler with console screen dump.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Handles unrecoverable kernel errors by stopping the scheduler, recording an
-- EMERG log entry, and rendering a structured diagnostic screen dump (reason,
-- current process, process table snapshot, recent kernel log tail) via
-- kernel/platform/ (ARCHITECTURE.md §9, ROADMAP.md M1-10).
--
-- Resource budgets (ARCHITECTURE.md §8):
--   * MAX_DUMP_PROCS = 8 process lines in screen dump
--   * MAX_DUMP_LOGS  = 8 recent kmsg lines in screen dump

local platform = require("kernel.platform")
local log = require("kernel.core.log")
local sched = require("kernel.sched")
local proc_mod = require("kernel.proc")

local M = {}

M.MAX_DUMP_PROCS = 8
M.MAX_DUMP_LOGS  = 8

local panicked = false
local last_panic = nil

--- Initialize or reset panic state.
-- @return boolean ok
function M.init()
    panicked = false
    last_panic = nil
    return true
end

--- Return true if the kernel has entered a panic state since init().
-- @return boolean
function M.has_panicked()
    return panicked
end

--- Return the last panic report table, or nil if none.
-- @return table|nil report { reason, detail, ts_ms, pid, dump }
function M.last()
    return last_panic
end

--- Build a formatted panic screen dump string without side effects.
-- @param reason string
-- @param detail string|nil
-- @return string dump
function M.format_dump(reason, detail)
    local lines = {}
    local function add(s)
        lines[#lines + 1] = s
    end

    add("=== ZENIX-CC KERNEL PANIC ===")
    add("Reason: " .. tostring(reason or "unspecified"))
    if detail ~= nil then
        add("Detail: " .. tostring(detail))
    end

    local cur = sched.current()
    if cur then
        add(string.format(
            "Current: pid=%s ppid=%s name=%s state=%s kind=%s",
            tostring(cur.pid), tostring(cur.ppid), tostring(cur.name),
            tostring(cur.state), tostring(cur.kind)
        ))
    else
        add("Current: <kernel / idle>")
    end

    local plist = proc_mod.list()
    add("Procs (" .. tostring(#plist) .. "):")
    local pmax = math.min(#plist, M.MAX_DUMP_PROCS)
    for i = 1, pmax do
        local p = plist[i]
        add(string.format(
            "  pid=%d ppid=%d state=%s name=%s",
            p.pid, p.ppid, tostring(p.state), tostring(p.name)
        ))
    end

    local entries = log.read()
    local start_i = math.max(1, #entries - M.MAX_DUMP_LOGS + 1)
    add("Recent kmsg (" .. tostring(#entries - start_i + 1) .. "):")
    for i = start_i, #entries do
        add("  " .. log.format_entry(entries[i]))
    end

    add("System halted.")
    return table.concat(lines, "\n") .. "\n"
end

--- Trigger a non-recoverable kernel panic with a console screen dump.
-- Stops the scheduler, logs EMERG, renders the dump, and records the panic report.
-- Never throws.
-- @param reason string Short description of the fatal condition.
-- @param opts table|nil { detail = string|nil, clear = boolean (default true) }
-- @return table report
function M.panic(reason, opts)
    opts = opts or {}
    panicked = true
    sched.stop()

    log.emerg("panic", tostring(reason or "unspecified"))
    local dump = M.format_dump(reason, opts.detail)

    local plat = platform.get()
    if opts.clear ~= false then
        plat.console.clear()
    end
    plat.console.write(dump)

    local cur = sched.current()
    last_panic = {
        reason = tostring(reason or "unspecified"),
        detail = opts.detail,
        ts_ms = plat.epoch_ms(),
        pid = cur and cur.pid or nil,
        dump = dump,
    }
    return last_panic
end

--- Kernel internal assertion: panics if `cond` is falsy.
-- @param cond any Condition expected to be truthy.
-- @param reason string Panic reason if falsy.
-- @param opts table|nil Optional panic options.
-- @return boolean ok True if cond was truthy, false after panic().
function M.assert(cond, reason, opts)
    if cond then
        return true
    end
    M.panic(reason or "assertion failed", opts)
    return false
end

--- Self-test: verify format_dump() produces a structured dump without panicking.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local dump = M.format_dump("selftest_probe", "ok")
    if not dump:find("ZENIX-CC KERNEL PANIC", 1, true)
        or not dump:find("selftest_probe", 1, true) then
        return false, "format_dump missing expected header/reason"
    end
    return true
end

return M
