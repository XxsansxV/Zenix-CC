-- tools/test-driver.lua - host-side test driver executed inside CraftOS-PC.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Invoked by tools/run-tests via `craftos --headless --script`. The repository is
-- mounted read-only at /zenix. Discovers `*_test.lua` files under
-- /zenix/tests/<suite>/ (suite = unit, conformance, integration), runs each test
-- and writes a machine-readable report to /zenix-result.txt (inside the throwaway
-- data directory), because headless stdout contains terminal redraw noise.
--
-- Test file format: the file returns a table mapping test names to functions.
-- A test passes if it returns without error and fails if it raises an error.
--
-- Arguments (via --args): "<suite> [name-filter]". Budget: every loop here is
-- bounded by the number of test files/tests; each test file is run to completion
-- (tests themselves must be bounded and must yield if long-running).
--
-- This file lives in tools/ (host-side harness), not in the kernel, so it may
-- use CC globals directly.

local ROOT = "/zenix"
local RESULT_PATH = "/zenix-result.txt"

local args = { ... }
local suite = args[1] or "unit"
local filter = args[2]

package.path = ROOT .. "/?.lua;" .. ROOT .. "/?/init.lua;" .. package.path

local pass, fail, files = 0, 0, 0
local report = {}

local function find_tests(dir, out)
    if not fs.isDir(dir) then
        return out
    end
    local entries = fs.list(dir)
    table.sort(entries)
    for _, name in ipairs(entries) do
        local path = fs.combine(dir, name)
        if fs.isDir(path) then
            find_tests(path, out)
        elseif name:match("_test%.lua$") then
            out[#out + 1] = path
        end
    end
    return out
end

local function write_result(status)
    local h = fs.open(RESULT_PATH, "w")
    if h then
        h.write(status .. " pass=" .. pass .. " fail=" .. fail .. " files=" .. files .. "\n")
        for _, line in ipairs(report) do
            h.write(line .. "\n")
        end
        h.close()
    end
end

local paths = find_tests(ROOT .. "/tests/" .. suite, {})

for _, path in ipairs(paths) do
    files = files + 1
    local rel = path:sub(#ROOT + 1)
    local chunk, lerr = loadfile(path, "t", _ENV)
    if not chunk then
        fail = fail + 1
        report[#report + 1] = "FAIL " .. rel .. ": load error: " .. tostring(lerr)
    else
        local ok, tests = pcall(chunk)
        if not ok or type(tests) ~= "table" then
            fail = fail + 1
            report[#report + 1] = "FAIL " .. rel .. ": "
                .. (ok and "test file must return a table" or tostring(tests))
        else
            local names = {}
            for name in pairs(tests) do
                names[#names + 1] = name
            end
            table.sort(names)
            for _, name in ipairs(names) do
                local full = rel .. "::" .. name
                if not filter or full:find(filter, 1, true) then
                    local tok, terr = pcall(tests[name])
                    if tok then
                        pass = pass + 1
                        report[#report + 1] = "PASS " .. full
                    else
                        fail = fail + 1
                        report[#report + 1] = "FAIL " .. full .. ": " .. tostring(terr)
                    end
                end
            end
        end
    end
end

write_result(fail == 0 and "OK" or "FAILED")
os.shutdown()
