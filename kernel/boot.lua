-- kernel/boot.lua - Zenix-CC kernel bootstrap, platform checks, and module loader.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Owns the ordered kernel bring-up sequence and early platform verification
-- (CC:Tweaked version, storage quota, Advanced Computer colour support, modem
-- presence, and bit32 availability) with actionable messages.
-- Uses kernel/platform/ exclusively; never calls CC globals directly.
-- Spec: DESIGN.md section 10 (Boot sequence), ARCHITECTURE.md section 2 & 9.

local platform = require("kernel.platform")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")

local M = {}

M.OS_NAME = "Zenix-CC"
M.VERSION = "0.0.1-dev"

M.MIN_CC_MAJOR = 1
M.MIN_CC_MINOR = 100
M.MIN_QUOTA_BYTES = 16 * 1024 * 1024  -- 16 MiB recommended (docs/setup.md §5.3)
M.MIN_FREE_BYTES  = 256 * 1024        -- 256 KiB minimum free space warning

-- Ordered core modules loaded during early boot (ARCHITECTURE.md §2).
M.CORE_MODULES = {
    "kernel.platform",
    "kernel.core.errno",
    "kernel.core.bitops",
    "kernel.core.util",
    "kernel.core.log",
    "kernel.core.event",
    "kernel.sched",
    "kernel.proc",
    "kernel.proc.loader",
    "kernel.proc.init_proc",
    "kernel.syscall",
    "kernel.dev.console",
    "kernel.dev.kmsg",
    "kernel.core.panic",
}

local function parse_cc_version(host)
    if type(host) ~= "string" then
        return nil, nil
    end
    local maj, min = host:match("ComputerCraft%s+(%d+)%.(%d+)")
    if not maj then
        return nil, nil
    end
    return tonumber(maj), tonumber(min)
end

--- Verify the underlying CC:Tweaked / CraftOS-PC platform capabilities.
-- Returns a structured report with fatal `errors` and non-fatal `warnings`, each
-- containing an actionable remediation hint. Never throws.
-- @param plat table|nil Optional platform backend (defaults to platform.get()).
-- @return table report { ok, errors, warnings, info, capacity, free_space, modems }
-- Spec: DESIGN.md section 10 step 2.
function M.check_platform(plat)
    plat = plat or platform.get()
    local errors = {}
    local warnings = {}
    local info = plat.info()

    -- 1. Required bitwise library (fatal if absent).
    if not info.has_bit32 then
        errors[#errors + 1] =
            "bit32 library missing; Zenix-CC requires CC:Tweaked (Lua 5.2 / Cobalt with bit32)"
    end

    -- 2. ComputerCraft / CC:Tweaked version check.
    local maj, min = parse_cc_version(info.host)
    if not maj then
        warnings[#warnings + 1] =
            "unrecognized host '" .. tostring(info.host)
            .. "'; Zenix-CC targets CC:Tweaked on Minecraft 1.21.1"
    elseif maj < M.MIN_CC_MAJOR or (maj == M.MIN_CC_MAJOR and min < M.MIN_CC_MINOR) then
        warnings[#warnings + 1] =
            "old ComputerCraft version (" .. tostring(info.host)
            .. "); upgrade to CC:Tweaked for Minecraft 1.21.1"
    end

    -- 3. Advanced Computer colour terminal check (non-fatal).
    if not info.is_color then
        warnings[#warnings + 1] =
            "non-color terminal detected; use an Advanced Computer for graphics and zenixwm"
    end

    -- 4. Storage quota and free space checks (DESIGN.md §6, docs/setup.md §5.3).
    local capacity = plat.fs.capacity()
    local free_space = plat.fs.free_space()
    if type(capacity) == "number" and capacity < M.MIN_QUOTA_BYTES then
        warnings[#warnings + 1] =
            "storage quota is " .. tostring(capacity)
            .. " bytes (< 16 MiB recommended); raise computer_space_limit in "
            .. "serverconfig/computercraft-server.toml (see docs/setup.md)"
    end
    if type(free_space) == "number" and free_space < M.MIN_FREE_BYTES then
        warnings[#warnings + 1] =
            "low free disk space (" .. tostring(free_space)
            .. " bytes); free space or raise computer_space_limit"
    end

    -- 5. Modem presence check (non-fatal).
    local modems = plat.modem.list()
    if #modems == 0 then
        warnings[#warnings + 1] =
            "no modem attached; networking will be unavailable until a modem is attached"
    end

    return {
        ok = (#errors == 0),
        errors = errors,
        warnings = warnings,
        info = info,
        capacity = capacity,
        free_space = free_space,
        modems = modems,
    }
end

--- Initialize the Zenix-CC kernel in deterministic module order.
-- @param opts table|nil { log_level = number, console_level = number|nil, quiet = boolean }
-- @return boolean|nil ok True on success, nil on fatal boot error.
-- @return table|number report_or_err Boot report table on success, or errno integer on failure.
-- @return table|nil report Boot report table when ok is nil.
-- Spec: DESIGN.md section 10 (Boot sequence).
function M.init(opts)
    opts = opts or {}
    local plat = platform.get()
    local quiet = (opts.quiet == true)

    -- 1. Load and initialize core modules in order.
    local loaded = {}
    for _, mod_name in ipairs(M.CORE_MODULES) do
        local ok_req, mod = pcall(require, mod_name)
        if not ok_req or type(mod) ~= "table" or type(mod.init) ~= "function" then
            if not quiet then
                plat.console.write(
                    M.OS_NAME .. ": fatal: failed to load " .. mod_name .. "\n"
                )
            end
            return nil, errno.ENOEXEC
        end
        local init_opts = nil
        if mod_name == "kernel.core.log" then
            init_opts = {
                level = opts.log_level or log.INFO,
                console_level = quiet and nil or (opts.console_level or log.WARN),
            }
        end
        local ok_init = mod.init(init_opts)
        if not ok_init then
            return nil, errno.EIO
        end
        loaded[#loaded + 1] = mod_name
    end

    -- 2. Print boot banner and record boot start.
    local banner = M.OS_NAME .. " " .. M.VERSION .. " booting..."
    if not quiet then
        plat.console.write(banner .. "\n")
    end
    log.info("boot", banner)
    log.info("boot", "loaded core modules: " .. table.concat(loaded, ", "))

    -- 3. Verify platform capabilities and report actionable warnings/errors.
    local report = M.check_platform(plat)
    report.loaded = loaded
    log.info("boot", "host=" .. tostring(report.info.host)
        .. " lua=" .. tostring(report.info.lua_version))

    for _, warn in ipairs(report.warnings) do
        log.warn("boot", warn)
    end
    for _, err_msg in ipairs(report.errors) do
        log.err("boot", err_msg)
    end

    if not report.ok then
        return nil, errno.ENODEV, report
    end
    return true, report
end

--- Run selftest() across all registered M1 kernel modules and return a summary.
-- @return table summary { ok = boolean, passed = number, failed = number, results = table }
function M.run_all_selftests()
    local results = {}
    local passed, failed = 0, 0
    for _, mod_name in ipairs(M.CORE_MODULES) do
        local ok_req, mod = pcall(require, mod_name)
        if not ok_req or type(mod) ~= "table" then
            failed = failed + 1
            results[#results + 1] = { name = mod_name, ok = false, msg = tostring(mod) }
        elseif type(mod.selftest) == "function" then
            local ok, msg = mod.selftest()
            if ok then
                passed = passed + 1
            else
                failed = failed + 1
            end
            results[#results + 1] = { name = mod_name, ok = (ok == true), msg = msg }
        end
    end
    return {
        ok = (failed == 0),
        passed = passed,
        failed = failed,
        results = results,
    }
end

--- Run self-tests for the kernel bootstrap and all core modules.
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
    local summary = M.run_all_selftests()
    if not summary.ok then
        for _, r in ipairs(summary.results) do
            if not r.ok then
                return false, r.name .. ": " .. tostring(r.msg)
            end
        end
    end
    return true
end

return M
