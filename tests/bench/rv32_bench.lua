-- tests/bench/rv32_bench.lua - M0-06 spike: minimal RV32I interpreter & benchmark.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Measures RV32I instructions/second in CraftOS-PC and in real CC:Tweaked (Cobalt)
-- to inform the M5 VM performance gate (DESIGN.md section 4.3, ROADMAP.md M0-06).
-- Compares two execution modes on the same 32-bit RV32I machine-code workloads:
--   1. "interpret":     fetch-decode-execute on every instruction.
--   2. "decoded_cache": decode each PC once into a cached instruction table.
--
-- Budget: `run()` executes at most `slice_budget` instructions per slice (default
-- 10,000) and yields via `platform.queue`/`platform.pull` between slices so long
-- runs never trip CC:Tweaked's yield timeout.
-- Spec: RISC-V Unprivileged ISA Specification v20191213, Chapter 2 (RV32I).

local platform = require("kernel.platform")

local M = {}

local band = bit32.band
local bor = bit32.bor
local bxor = bit32.bxor
local lshift = bit32.lshift
local rshift = bit32.rshift
local arshift = bit32.arshift

local MASK32 = 0xFFFFFFFF
local SIGN32 = 0x80000000
local TWO32 = 0x100000000

M.DEFAULT_SLICE_BUDGET = 10000

local function to_s32(v)
    if v >= SIGN32 then
        return v - TWO32
    end
    return v
end

local function to_u32(v)
    return band(v, MASK32)
end

local function sext(val, bits)
    local sign = lshift(1, bits - 1)
    if val >= sign then
        return val - lshift(1, bits)
    end
    return val
end

----------------------------------------------------------------------------
-- Minimal RV32I instruction encoder (for building benchmark & test programs)
----------------------------------------------------------------------------

M.encode = {}

--- Encode an R-type instruction (ADD, SUB, SLL, SLT, SLTU, XOR, SRL, SRA, OR, AND).
function M.encode.r(opcode, rd, funct3, rs1, rs2, funct7)
    return bor(
        band(opcode, 0x7F),
        lshift(band(rd, 0x1F), 7),
        lshift(band(funct3, 0x7), 12),
        lshift(band(rs1, 0x1F), 15),
        lshift(band(rs2, 0x1F), 20),
        lshift(band(funct7 or 0, 0x7F), 25)
    )
end

--- Encode an I-type instruction (ADDI, LW, JALR, ECALL, ...).
function M.encode.i(opcode, rd, funct3, rs1, imm)
    local uimm = band(imm, 0xFFF)
    return bor(
        band(opcode, 0x7F),
        lshift(band(rd, 0x1F), 7),
        lshift(band(funct3, 0x7), 12),
        lshift(band(rs1, 0x1F), 15),
        lshift(uimm, 20)
    )
end

--- Encode an S-type instruction (SW).
function M.encode.s(opcode, funct3, rs1, rs2, imm)
    local uimm = band(imm, 0xFFF)
    local lo = band(uimm, 0x1F)
    local hi = rshift(uimm, 5)
    return bor(
        band(opcode, 0x7F),
        lshift(lo, 7),
        lshift(band(funct3, 0x7), 12),
        lshift(band(rs1, 0x1F), 15),
        lshift(band(rs2, 0x1F), 20),
        lshift(hi, 25)
    )
end

--- Encode a B-type instruction (BEQ, BNE, BLT, BGE, BLTU, BGEU).
function M.encode.b(opcode, funct3, rs1, rs2, imm)
    local uimm = band(imm, 0x1FFF)
    local b11 = band(rshift(uimm, 11), 0x1)
    local b4_1 = band(rshift(uimm, 1), 0xF)
    local b10_5 = band(rshift(uimm, 5), 0x3F)
    local b12 = band(rshift(uimm, 12), 0x1)
    return bor(
        band(opcode, 0x7F),
        lshift(b11, 7),
        lshift(b4_1, 8),
        lshift(band(funct3, 0x7), 12),
        lshift(band(rs1, 0x1F), 15),
        lshift(band(rs2, 0x1F), 20),
        lshift(b10_5, 25),
        lshift(b12, 31)
    )
end

--- Encode a U-type instruction (LUI, AUIPC).
function M.encode.u(opcode, rd, imm)
    return bor(
        band(opcode, 0x7F),
        lshift(band(rd, 0x1F), 7),
        band(imm, 0xFFFFF000)
    )
end

--- Encode a J-type instruction (JAL).
function M.encode.j(opcode, rd, imm)
    local uimm = band(imm, 0x1FFFFF)
    local b19_12 = band(rshift(uimm, 12), 0xFF)
    local b11 = band(rshift(uimm, 11), 0x1)
    local b10_1 = band(rshift(uimm, 1), 0x3FF)
    local b20 = band(rshift(uimm, 20), 0x1)
    return bor(
        band(opcode, 0x7F),
        lshift(band(rd, 0x1F), 7),
        lshift(b19_12, 12),
        lshift(b11, 20),
        lshift(b10_1, 21),
        lshift(b20, 31)
    )
end

----------------------------------------------------------------------------
-- CPU state and RV32I execution
----------------------------------------------------------------------------

--- Create a new RV32I CPU state with word-addressed memory.
-- @param program table Array of 32-bit instruction words loaded at address 0.
-- @param mem_words number|nil Total 32-bit words of RAM (default 4096 = 16 KiB).
-- @return table cpu
function M.new_cpu(program, mem_words)
    local words = mem_words or 4096
    local mem = {}
    for i = 0, words - 1 do
        mem[i] = 0
    end
    for i = 1, #program do
        mem[i - 1] = band(program[i], MASK32)
    end
    local regs = {}
    for i = 0, 31 do
        regs[i] = 0
    end
    return {
        regs = regs,
        pc = 0,
        mem = mem,
        mem_words = words,
        instructions = 0,
        halted = false,
        trap = nil,
        cache = {},
    }
end

local function decode_word(inst)
    local op = band(inst, 0x7F)
    local rd = band(rshift(inst, 7), 0x1F)
    local f3 = band(rshift(inst, 12), 0x7)
    local rs1 = band(rshift(inst, 15), 0x1F)
    local rs2 = band(rshift(inst, 20), 0x1F)
    local f7 = rshift(inst, 25)
    local imm = 0
    if op == 0x13 or op == 0x03 or op == 0x67 or op == 0x73 then
        imm = sext(rshift(inst, 20), 12)
    elseif op == 0x23 then
        local u = bor(band(rshift(inst, 7), 0x1F), lshift(rshift(inst, 25), 5))
        imm = sext(u, 12)
    elseif op == 0x63 then
        local u = bor(
            lshift(band(rshift(inst, 8), 0xF), 1),
            lshift(band(rshift(inst, 25), 0x3F), 5),
            lshift(band(rshift(inst, 7), 0x1), 11),
            lshift(rshift(inst, 31), 12)
        )
        imm = sext(u, 13)
    elseif op == 0x37 or op == 0x17 then
        imm = band(inst, 0xFFFFF000)
    elseif op == 0x6F then
        local u = bor(
            lshift(band(rshift(inst, 21), 0x3FF), 1),
            lshift(band(rshift(inst, 20), 0x1), 11),
            lshift(band(rshift(inst, 12), 0xFF), 12),
            lshift(rshift(inst, 31), 20)
        )
        imm = sext(u, 21)
    end
    return { op = op, rd = rd, f3 = f3, rs1 = rs1, rs2 = rs2, f7 = f7, imm = imm }
end

--- Execute up to `budget` RV32I instructions in "interpret" mode.
-- @param cpu table CPU state from new_cpu().
-- @param budget number Max instructions to execute in this slice.
-- @return number executed Number of instructions executed in this slice.
function M.step_interpret(cpu, budget)
    local regs = cpu.regs
    local mem = cpu.mem
    local mem_words = cpu.mem_words
    local pc = cpu.pc
    local executed = 0

    while executed < budget and not cpu.halted do
        local widx = rshift(pc, 2)
        local inst = mem[widx]
        if inst == nil then
            cpu.halted = true
            cpu.trap = "fetch_oob"
            break
        end

        local op = band(inst, 0x7F)
        local rd = band(rshift(inst, 7), 0x1F)
        local f3 = band(rshift(inst, 12), 0x7)
        local rs1 = band(rshift(inst, 15), 0x1F)
        local rs2 = band(rshift(inst, 20), 0x1F)
        local next_pc = pc + 4

        if op == 0x13 then
            -- OP-IMM
            local imm = sext(rshift(inst, 20), 12)
            local a = regs[rs1]
            local res
            if f3 == 0 then
                res = band(a + imm, MASK32)
            elseif f3 == 2 then
                res = (to_s32(a) < imm) and 1 or 0
            elseif f3 == 3 then
                res = (a < band(imm, MASK32)) and 1 or 0
            elseif f3 == 4 then
                res = bxor(a, band(imm, MASK32))
            elseif f3 == 6 then
                res = bor(a, band(imm, MASK32))
            elseif f3 == 7 then
                res = band(a, band(imm, MASK32))
            elseif f3 == 1 then
                res = lshift(a, band(imm, 0x1F))
            elseif f3 == 5 then
                local sh = band(imm, 0x1F)
                if rshift(inst, 25) == 0x20 then
                    res = arshift(a, sh)
                else
                    res = rshift(a, sh)
                end
            else
                cpu.halted = true
                cpu.trap = "illegal_op_imm"
                break
            end
            if rd ~= 0 then
                regs[rd] = res
            end
        elseif op == 0x33 then
            -- OP
            local f7 = rshift(inst, 25)
            local a, b = regs[rs1], regs[rs2]
            local res
            if f3 == 0 then
                if f7 == 0x20 then
                    res = band(a - b, MASK32)
                else
                    res = band(a + b, MASK32)
                end
            elseif f3 == 1 then
                res = lshift(a, band(b, 0x1F))
            elseif f3 == 2 then
                res = (to_s32(a) < to_s32(b)) and 1 or 0
            elseif f3 == 3 then
                res = (a < b) and 1 or 0
            elseif f3 == 4 then
                res = bxor(a, b)
            elseif f3 == 5 then
                local sh = band(b, 0x1F)
                if f7 == 0x20 then
                    res = arshift(a, sh)
                else
                    res = rshift(a, sh)
                end
            elseif f3 == 6 then
                res = bor(a, b)
            elseif f3 == 7 then
                res = band(a, b)
            else
                cpu.halted = true
                cpu.trap = "illegal_op"
                break
            end
            if rd ~= 0 then
                regs[rd] = res
            end
        elseif op == 0x63 then
            -- BRANCH
            local a, b = regs[rs1], regs[rs2]
            local taken = false
            if f3 == 0 then
                taken = (a == b)
            elseif f3 == 1 then
                taken = (a ~= b)
            elseif f3 == 4 then
                taken = (to_s32(a) < to_s32(b))
            elseif f3 == 5 then
                taken = (to_s32(a) >= to_s32(b))
            elseif f3 == 6 then
                taken = (a < b)
            elseif f3 == 7 then
                taken = (a >= b)
            else
                cpu.halted = true
                cpu.trap = "illegal_branch"
                break
            end
            if taken then
                local u = bor(
                    lshift(band(rshift(inst, 8), 0xF), 1),
                    lshift(band(rshift(inst, 25), 0x3F), 5),
                    lshift(band(rshift(inst, 7), 0x1), 11),
                    lshift(rshift(inst, 31), 12)
                )
                next_pc = band(pc + sext(u, 13), MASK32)
            end
        elseif op == 0x03 then
            -- LOAD (LW)
            if f3 ~= 2 then
                cpu.halted = true
                cpu.trap = "unsupported_load"
                break
            end
            local addr = band(regs[rs1] + sext(rshift(inst, 20), 12), MASK32)
            local idx = rshift(addr, 2)
            if band(addr, 3) ~= 0 or idx >= mem_words then
                cpu.halted = true
                cpu.trap = "load_fault"
                break
            end
            if rd ~= 0 then
                regs[rd] = mem[idx]
            end
        elseif op == 0x23 then
            -- STORE (SW)
            if f3 ~= 2 then
                cpu.halted = true
                cpu.trap = "unsupported_store"
                break
            end
            local u = bor(band(rshift(inst, 7), 0x1F), lshift(rshift(inst, 25), 5))
            local addr = band(regs[rs1] + sext(u, 12), MASK32)
            local idx = rshift(addr, 2)
            if band(addr, 3) ~= 0 or idx >= mem_words then
                cpu.halted = true
                cpu.trap = "store_fault"
                break
            end
            mem[idx] = regs[rs2]
        elseif op == 0x37 then
            -- LUI
            if rd ~= 0 then
                regs[rd] = band(inst, 0xFFFFF000)
            end
        elseif op == 0x17 then
            -- AUIPC
            if rd ~= 0 then
                regs[rd] = band(pc + band(inst, 0xFFFFF000), MASK32)
            end
        elseif op == 0x6F then
            -- JAL
            local u = bor(
                lshift(band(rshift(inst, 21), 0x3FF), 1),
                lshift(band(rshift(inst, 20), 0x1), 11),
                lshift(band(rshift(inst, 12), 0xFF), 12),
                lshift(rshift(inst, 31), 20)
            )
            if rd ~= 0 then
                regs[rd] = band(next_pc, MASK32)
            end
            next_pc = band(pc + sext(u, 21), MASK32)
        elseif op == 0x67 then
            -- JALR
            local target = band(regs[rs1] + sext(rshift(inst, 20), 12), 0xFFFFFFFE)
            if rd ~= 0 then
                regs[rd] = band(next_pc, MASK32)
            end
            next_pc = target
        elseif op == 0x73 then
            -- ECALL (halt for spike)
            cpu.halted = true
            cpu.trap = "ecall"
            executed = executed + 1
            pc = next_pc
            break
        else
            cpu.halted = true
            cpu.trap = "illegal_opcode"
            break
        end

        pc = next_pc
        executed = executed + 1
    end

    cpu.pc = pc
    cpu.instructions = cpu.instructions + executed
    return executed
end

--- Execute up to `budget` RV32I instructions using a per-PC decoded instruction cache.
-- @param cpu table CPU state from new_cpu().
-- @param budget number Max instructions to execute in this slice.
-- @return number executed Number of instructions executed in this slice.
function M.step_cached(cpu, budget)
    local regs = cpu.regs
    local mem = cpu.mem
    local mem_words = cpu.mem_words
    local cache = cpu.cache
    local pc = cpu.pc
    local executed = 0

    while executed < budget and not cpu.halted do
        local dec = cache[pc]
        if dec == nil then
            local inst = mem[rshift(pc, 2)]
            if inst == nil then
                cpu.halted = true
                cpu.trap = "fetch_oob"
                break
            end
            dec = decode_word(inst)
            cache[pc] = dec
        end

        local op = dec.op
        local rd = dec.rd
        local f3 = dec.f3
        local next_pc = pc + 4

        if op == 0x13 then
            local a = regs[dec.rs1]
            local imm = dec.imm
            local res
            if f3 == 0 then
                res = band(a + imm, MASK32)
            elseif f3 == 2 then
                res = (to_s32(a) < imm) and 1 or 0
            elseif f3 == 3 then
                res = (a < band(imm, MASK32)) and 1 or 0
            elseif f3 == 4 then
                res = bxor(a, band(imm, MASK32))
            elseif f3 == 6 then
                res = bor(a, band(imm, MASK32))
            elseif f3 == 7 then
                res = band(a, band(imm, MASK32))
            elseif f3 == 1 then
                res = lshift(a, band(imm, 0x1F))
            elseif f3 == 5 then
                local sh = band(imm, 0x1F)
                res = (dec.f7 == 0x20) and arshift(a, sh) or rshift(a, sh)
            else
                cpu.halted = true
                cpu.trap = "illegal_op_imm"
                break
            end
            if rd ~= 0 then
                regs[rd] = res
            end
        elseif op == 0x33 then
            local a, b = regs[dec.rs1], regs[dec.rs2]
            local res
            if f3 == 0 then
                res = (dec.f7 == 0x20) and band(a - b, MASK32) or band(a + b, MASK32)
            elseif f3 == 1 then
                res = lshift(a, band(b, 0x1F))
            elseif f3 == 2 then
                res = (to_s32(a) < to_s32(b)) and 1 or 0
            elseif f3 == 3 then
                res = (a < b) and 1 or 0
            elseif f3 == 4 then
                res = bxor(a, b)
            elseif f3 == 5 then
                local sh = band(b, 0x1F)
                res = (dec.f7 == 0x20) and arshift(a, sh) or rshift(a, sh)
            elseif f3 == 6 then
                res = bor(a, b)
            elseif f3 == 7 then
                res = band(a, b)
            else
                cpu.halted = true
                cpu.trap = "illegal_op"
                break
            end
            if rd ~= 0 then
                regs[rd] = res
            end
        elseif op == 0x63 then
            local a, b = regs[dec.rs1], regs[dec.rs2]
            local taken = false
            if f3 == 0 then
                taken = (a == b)
            elseif f3 == 1 then
                taken = (a ~= b)
            elseif f3 == 4 then
                taken = (to_s32(a) < to_s32(b))
            elseif f3 == 5 then
                taken = (to_s32(a) >= to_s32(b))
            elseif f3 == 6 then
                taken = (a < b)
            elseif f3 == 7 then
                taken = (a >= b)
            else
                cpu.halted = true
                cpu.trap = "illegal_branch"
                break
            end
            if taken then
                next_pc = band(pc + dec.imm, MASK32)
            end
        elseif op == 0x03 then
            if f3 ~= 2 then
                cpu.halted = true
                cpu.trap = "unsupported_load"
                break
            end
            local addr = band(regs[dec.rs1] + dec.imm, MASK32)
            local idx = rshift(addr, 2)
            if band(addr, 3) ~= 0 or idx >= mem_words then
                cpu.halted = true
                cpu.trap = "load_fault"
                break
            end
            if rd ~= 0 then
                regs[rd] = mem[idx]
            end
        elseif op == 0x23 then
            if f3 ~= 2 then
                cpu.halted = true
                cpu.trap = "unsupported_store"
                break
            end
            local addr = band(regs[dec.rs1] + dec.imm, MASK32)
            local idx = rshift(addr, 2)
            if band(addr, 3) ~= 0 or idx >= mem_words then
                cpu.halted = true
                cpu.trap = "store_fault"
                break
            end
            mem[idx] = regs[dec.rs2]
        elseif op == 0x37 then
            if rd ~= 0 then
                regs[rd] = dec.imm
            end
        elseif op == 0x17 then
            if rd ~= 0 then
                regs[rd] = band(pc + dec.imm, MASK32)
            end
        elseif op == 0x6F then
            if rd ~= 0 then
                regs[rd] = band(next_pc, MASK32)
            end
            next_pc = band(pc + dec.imm, MASK32)
        elseif op == 0x67 then
            local target = band(regs[dec.rs1] + dec.imm, 0xFFFFFFFE)
            if rd ~= 0 then
                regs[rd] = band(next_pc, MASK32)
            end
            next_pc = target
        elseif op == 0x73 then
            cpu.halted = true
            cpu.trap = "ecall"
            executed = executed + 1
            pc = next_pc
            break
        else
            cpu.halted = true
            cpu.trap = "illegal_opcode"
            break
        end

        pc = next_pc
        executed = executed + 1
    end

    cpu.pc = pc
    cpu.instructions = cpu.instructions + executed
    return executed
end

----------------------------------------------------------------------------
-- Benchmark workloads (all verified RV32I machine code)
----------------------------------------------------------------------------

M.workloads = {}

--- Workload 1: Tight ALU + branch countdown sum (1 + 2 + ... + n).
-- Result in x10 (a0) mod 2^32.
function M.workloads.alu_sum(n)
    local E = M.encode
    local prog = {
        -- x1 = 0 (sum), x2 = n (counter, passed via regs[2] or imm)
        E.i(0x13, 1, 0, 0, 0),       -- 0x00: addi x1, x0, 0
        -- loop (0x04):
        E.r(0x33, 1, 0, 1, 2, 0),    -- 0x04: add  x1, x1, x2
        E.i(0x13, 2, 0, 2, -1),      -- 0x08: addi x2, x2, -1
        E.b(0x63, 1, 2, 0, -8),      -- 0x0C: bne  x2, x0, -8 (to 0x04)
        E.i(0x13, 10, 0, 1, 0),      -- 0x10: addi x10, x1, 0
        E.i(0x73, 0, 0, 0, 0),       -- 0x14: ecall
    }
    local expected = to_u32((n * (n + 1)) / 2)
    return {
        name = "alu_sum",
        program = prog,
        init = function(cpu)
            cpu.regs[2] = to_u32(n)
        end,
        verify = function(cpu)
            return cpu.trap == "ecall" and cpu.regs[10] == expected,
                "expected x10=" .. tostring(expected) .. " got " .. tostring(cpu.regs[10])
        end,
    }
end

--- Workload 2: Memory fill + sum loop (writes `len` words, then sums them `rounds` times).
-- Exercises SW, LW, ADDI, ADD, BLT, BNE. Data buffer at byte offset 0x100 (word 64).
function M.workloads.mem_sweep(len, rounds)
    local E = M.encode
    local prog = {
        -- x3 = base (0x100), x4 = len (in regs[4]), x5 = rounds (in regs[5])
        E.i(0x13, 3, 0, 0, 0x100),   -- 0x00: addi x3, x0, 256
        E.i(0x13, 6, 0, 0, 0),       -- 0x04: addi x6, x0, 0 (i = 0)
        E.i(0x13, 7, 0, 3, 0),       -- 0x08: addi x7, x3, 0 (ptr = base)
        -- fill_loop (0x0C):
        E.s(0x23, 2, 7, 6, 0),       -- 0x0C: sw   x6, 0(x7)
        E.i(0x13, 6, 0, 6, 1),       -- 0x10: addi x6, x6, 1
        E.i(0x13, 7, 0, 7, 4),       -- 0x14: addi x7, x7, 4
        E.b(0x63, 4, 6, 4, -12),     -- 0x18: blt  x6, x4, -12 (to 0x0C)
        -- sum_rounds (0x1C):
        E.i(0x13, 10, 0, 0, 0),      -- 0x1C: addi x10, x0, 0 (total)
        -- outer (0x20):
        E.i(0x13, 6, 0, 0, 0),       -- 0x20: addi x6, x0, 0 (i = 0)
        E.i(0x13, 7, 0, 3, 0),       -- 0x24: addi x7, x3, 0 (ptr = base)
        -- inner (0x28):
        E.i(0x03, 8, 2, 7, 0),       -- 0x28: lw   x8, 0(x7)
        E.r(0x33, 10, 0, 10, 8, 0),  -- 0x2C: add  x10, x10, x8
        E.i(0x13, 6, 0, 6, 1),       -- 0x30: addi x6, x6, 1
        E.i(0x13, 7, 0, 7, 4),       -- 0x34: addi x7, x7, 4
        E.b(0x63, 4, 6, 4, -16),     -- 0x38: blt  x6, x4, -16 (to 0x28)
        E.i(0x13, 5, 0, 5, -1),      -- 0x3C: addi x5, x5, -1
        E.b(0x63, 1, 5, 0, -32),     -- 0x40: bne  x5, x0, -32 (to 0x20)
        E.i(0x73, 0, 0, 0, 0),       -- 0x44: ecall
    }
    local one_round = ((len - 1) * len) / 2
    local expected = to_u32(one_round * rounds)
    return {
        name = "mem_sweep",
        program = prog,
        mem_words = 64 + len + 16,
        init = function(cpu)
            cpu.regs[4] = to_u32(len)
            cpu.regs[5] = to_u32(rounds)
        end,
        verify = function(cpu)
            return cpu.trap == "ecall" and cpu.regs[10] == expected,
                "expected x10=" .. tostring(expected) .. " got " .. tostring(cpu.regs[10])
        end,
    }
end

--- Workload 3: Mixed ALU + bitwise xorshift32 PRNG loop (`iters` steps).
-- Exercises SLLI, SRLI, XOR, ADDI, BNE. Result in x10 (a0).
function M.workloads.xorshift32(iters, seed)
    local E = M.encode
    local s0 = to_u32(seed or 0x12345678)
    local prog = {
        -- x1 = state (init), x2 = iters (init)
        -- loop (0x00):
        E.i(0x13, 3, 1, 1, 13),      -- 0x00: slli x3, x1, 13
        E.r(0x33, 1, 4, 1, 3, 0),    -- 0x04: xor  x1, x1, x3
        E.i(0x13, 3, 5, 1, 17),      -- 0x08: srli x3, x1, 17
        E.r(0x33, 1, 4, 1, 3, 0),    -- 0x0C: xor  x1, x1, x3
        E.i(0x13, 3, 1, 1, 5),       -- 0x10: slli x3, x1, 5
        E.r(0x33, 1, 4, 1, 3, 0),    -- 0x14: xor  x1, x1, x3
        E.i(0x13, 2, 0, 2, -1),      -- 0x18: addi x2, x2, -1
        E.b(0x63, 1, 2, 0, -28),     -- 0x1C: bne  x2, x0, -28 (to 0x00)
        E.i(0x13, 10, 0, 1, 0),      -- 0x20: addi x10, x1, 0
        E.i(0x73, 0, 0, 0, 0),       -- 0x24: ecall
    }
    -- Reference calculation in Lua
    local x = s0
    for _ = 1, iters do
        x = bxor(x, lshift(x, 13))
        x = bxor(x, rshift(x, 17))
        x = bxor(x, lshift(x, 5))
    end
    local expected = x
    return {
        name = "xorshift32",
        program = prog,
        init = function(cpu)
            cpu.regs[1] = s0
            cpu.regs[2] = to_u32(iters)
        end,
        verify = function(cpu)
            return cpu.trap == "ecall" and cpu.regs[10] == expected,
                "expected x10=" .. tostring(expected) .. " got " .. tostring(cpu.regs[10])
        end,
    }
end

----------------------------------------------------------------------------
-- Timed benchmark runner (yields between slices via platform shim)
----------------------------------------------------------------------------

local function yield_slice(plat)
    plat.queue("zenix_bench_yield")
    for _ = 1, 64 do
        local ev = plat.pull()
        if ev == "zenix_bench_yield" or ev == nil then
            return
        end
    end
end

--- Run a single workload to completion in budgeted slices and measure speed.
-- @param workload table Workload descriptor from M.workloads.*
-- @param opts table|nil { mode = "interpret"|"decoded_cache", slice_budget = number,
--                         max_slices = number, yield = boolean }
-- @return table result { name, mode, instructions, slices, elapsed_ms, ips, ok, err }
function M.run_workload(workload, opts)
    opts = opts or {}
    local mode = opts.mode or "interpret"
    local budget = opts.slice_budget or M.DEFAULT_SLICE_BUDGET
    local max_slices = opts.max_slices or 10000
    local do_yield = (opts.yield ~= false)
    local step = (mode == "decoded_cache") and M.step_cached or M.step_interpret

    local cpu = M.new_cpu(workload.program, workload.mem_words)
    if workload.init then
        workload.init(cpu)
    end

    local plat = platform.get()
    local t0 = plat.epoch_ms()
    local slices = 0
    while not cpu.halted and slices < max_slices do
        step(cpu, budget)
        slices = slices + 1
        if not cpu.halted and do_yield then
            yield_slice(plat)
        end
    end
    local elapsed_ms = plat.epoch_ms() - t0
    local ok, err = workload.verify(cpu)
    local ips = (elapsed_ms > 0) and (cpu.instructions * 1000 / elapsed_ms) or 0
    return {
        name = workload.name,
        mode = mode,
        instructions = cpu.instructions,
        slices = slices,
        elapsed_ms = elapsed_ms,
        ips = ips,
        ok = ok,
        err = err,
    }
end

--- Run the full M0-06 benchmark suite (both interpret and decoded_cache modes).
-- @param opts table|nil { alu_n, mem_len, mem_rounds, xor_iters, slice_budget, yield }
-- @return table results Array of result tables from run_workload().
function M.run_benchmarks(opts)
    opts = opts or {}
    local suites = {
        M.workloads.alu_sum(opts.alu_n or 200000),
        M.workloads.mem_sweep(opts.mem_len or 256, opts.mem_rounds or 400),
        M.workloads.xorshift32(opts.xor_iters or 100000, 0x12345678),
    }
    local results = {}
    for _, mode in ipairs({ "interpret", "decoded_cache" }) do
        for _, w in ipairs(suites) do
            results[#results + 1] = M.run_workload(w, {
                mode = mode,
                slice_budget = opts.slice_budget or M.DEFAULT_SLICE_BUDGET,
                yield = opts.yield,
            })
        end
    end
    return results
end

--- Self-test: verify small workloads pass in both modes.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    local results = M.run_benchmarks({
        alu_n = 100,
        mem_len = 16,
        mem_rounds = 4,
        xor_iters = 50,
        slice_budget = 25,
        yield = false,
    })
    for _, r in ipairs(results) do
        if not r.ok then
            return false, r.name .. "/" .. r.mode .. ": " .. tostring(r.err)
        end
    end
    return true
end

return M
