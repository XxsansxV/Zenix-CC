-- tests/unit/bench/rv32_bench_test.lua - unit tests for M0-06 RV32I spike.
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local bench = require("tests.bench.rv32_bench")

local T = {}

local function run_both(program, init_fn, check_fn)
    for _, step in ipairs({ bench.step_interpret, bench.step_cached }) do
        local cpu = bench.new_cpu(program)
        if init_fn then
            init_fn(cpu)
        end
        step(cpu, 1000)
        assert(cpu.halted and cpu.trap == "ecall",
            "expected ecall halt, got " .. tostring(cpu.trap))
        check_fn(cpu)
    end
end

function T.selftest_passes()
    local m = mock.new()
    platform.set(m)
    local ok, err = bench.selftest()
    platform.reset()
    assert(ok, tostring(err))
end

function T.x0_is_hardwired_zero()
    local E = bench.encode
    local prog = {
        E.i(0x13, 0, 0, 0, 42),      -- addi x0, x0, 42 (must be ignored)
        E.i(0x13, 1, 0, 0, 7),       -- addi x1, x0, 7
        E.i(0x73, 0, 0, 0, 0),       -- ecall
    }
    run_both(prog, nil, function(cpu)
        assert(cpu.regs[0] == 0, "x0 must remain 0")
        assert(cpu.regs[1] == 7, "x1 must be 7")
    end)
end

function T.alu_and_shift_ops()
    local E = bench.encode
    local prog = {
        E.i(0x13, 1, 0, 0, -5),      -- addi x1, x0, -5 (0xFFFFFFFB)
        E.i(0x13, 2, 0, 0, 10),      -- addi x2, x0, 10
        E.r(0x33, 3, 0, 1, 2, 0),    -- add  x3, x1, x2 -> 5
        E.r(0x33, 4, 0, 2, 1, 0x20), -- sub  x4, x2, x1 -> 15
        E.r(0x33, 5, 2, 1, 2, 0),    -- slt  x5, x1, x2 -> 1 (-5 < 10)
        E.r(0x33, 6, 3, 1, 2, 0),    -- sltu x6, x1, x2 -> 0 (0xFFFFFFFB > 10)
        E.i(0x13, 7, 5, 1, 1 + 0x400), -- srai x7, x1, 1 -> -3 (0xFFFFFFFD)
        E.i(0x73, 0, 0, 0, 0),       -- ecall
    }
    run_both(prog, nil, function(cpu)
        assert(cpu.regs[3] == 5, "add failed")
        assert(cpu.regs[4] == 15, "sub failed")
        assert(cpu.regs[5] == 1, "slt signed failed")
        assert(cpu.regs[6] == 0, "sltu unsigned failed")
        assert(cpu.regs[7] == 0xFFFFFFFD, "srai failed: " .. tostring(cpu.regs[7]))
    end)
end

function T.lui_auipc_jal_jalr_lw_sw()
    local E = bench.encode
    local prog = {
        E.u(0x37, 1, 0x12345000),    -- 0x00: lui   x1, 0x12345
        E.u(0x17, 2, 0x00001000),    -- 0x04: auipc x2, 1 -> 0x1004
        E.i(0x13, 3, 0, 0, 0x100),   -- 0x08: addi  x3, x0, 0x100
        E.s(0x23, 2, 3, 1, 4),       -- 0x0C: sw    x1, 4(x3)
        E.i(0x03, 4, 2, 3, 4),       -- 0x10: lw    x4, 4(x3)
        E.j(0x6F, 5, 8),             -- 0x14: jal   x5, +8 (to 0x1C), x5 = 0x18
        E.i(0x13, 6, 0, 0, 99),      -- 0x18: skipped
        E.i(0x13, 7, 0, 0, 0x24),    -- 0x1C: addi  x7, x0, 0x24
        E.i(0x67, 8, 0, 7, 0),       -- 0x20: jalr  x8, 0(x7) -> pc=0x24, x8=0x24
        E.i(0x73, 0, 0, 0, 0),       -- 0x24: ecall
    }
    run_both(prog, nil, function(cpu)
        assert(cpu.regs[1] == 0x12345000)
        assert(cpu.regs[2] == 0x00001004)
        assert(cpu.regs[4] == 0x12345000)
        assert(cpu.regs[5] == 0x18)
        assert(cpu.regs[6] == 0)
        assert(cpu.regs[8] == 0x24)
    end)
end

function T.preemption_budget_stops_and_resumes()
    local w = bench.workloads.alu_sum(100)
    for _, step in ipairs({ bench.step_interpret, bench.step_cached }) do
        local cpu = bench.new_cpu(w.program)
        w.init(cpu)
        local slices = 0
        while not cpu.halted and slices < 100 do
            local n = step(cpu, 10)
            assert(n <= 10, "exceeded slice budget")
            slices = slices + 1
        end
        assert(cpu.halted and slices > 1, "expected multiple slices")
        local ok, err = w.verify(cpu)
        assert(ok, tostring(err))
    end
end

function T.mock_platform_benchmark_runs()
    local m = mock.new()
    platform.set(m)
    local res = bench.run_workload(bench.workloads.xorshift32(20, 0xCAFEBABE), {
        mode = "decoded_cache",
        slice_budget = 15,
        yield = true,
    })
    platform.reset()
    assert(res.ok, tostring(res.err))
    assert(res.instructions == 20 * 8 + 2, "unexpected count: " .. tostring(res.instructions))
    assert(res.slices > 1)
end

return T
