-- tests/unit/sched/sched_test.lua - unit tests for kernel/sched (M1-04).
-- SPDX-License-Identifier: GPL-3.0-or-later

local platform = require("kernel.platform")
local mock = require("kernel.platform.mock")
local errno = require("kernel.core.errno")
local log = require("kernel.core.log")
local event = require("kernel.core.event")
local timer = require("kernel.sched.timer")
local waitq = require("kernel.sched.waitq")
local sched = require("kernel.sched")

local T = {}

local function with_mock(opts, fn)
    local m = mock.new({ epoch_ms = 1000 })
    platform.set(m)
    log.init({ level = log.DEBUG, console_level = nil })
    event.init()
    sched.init(opts)
    local ok, err = pcall(fn, m)
    sched.shutdown()
    event.shutdown()
    platform.reset()
    assert(ok, tostring(err))
end

function T.selftest_passes()
    with_mock({}, function()
        local ok, err = sched.selftest()
        assert(ok, tostring(err))
    end)
end

function T.timers_fire_in_deadline_order_and_cancel()
    with_mock({}, function(m)
        local order = {}
        local id1 = assert(timer.after(300, function() order[#order + 1] = "300" end))
        local id2 = assert(timer.after(100, function() order[#order + 1] = "100a" end))
        local id3 = assert(timer.after(100, function() order[#order + 1] = "100b" end))
        local id4 = assert(timer.after(200, function() order[#order + 1] = "200" end))
        assert(timer.cancel(id4) == true)
        assert(timer.cancel(id4) == nil)
        assert(timer.next_delay_ms() == 100)

        m.mock.advance(100)
        assert(timer.fire_due() == 2)
        assert(table.concat(order, ",") == "100a,100b")
        assert(timer.next_delay_ms() == 200)

        m.mock.advance(200)
        assert(timer.fire_due() == 1)
        assert(table.concat(order, ",") == "100a,100b,300")
        assert(timer.count() == 0 and id1 and id2 and id3)
    end)
end

function T.round_robin_and_task_budget()
    with_mock({ max_tasks_per_tick = 2 }, function()
        local trace = {}
        local function make_task(name, steps)
            local n = 0
            return {
                id = name,
                run = function(self)
                    n = n + 1
                    trace[#trace + 1] = name .. n
                    if n >= steps then
                        self.state = "ZOMBIE"
                    end
                end,
            }
        end
        sched.enqueue(make_task("A", 2))
        sched.enqueue(make_task("B", 2))
        sched.enqueue(make_task("C", 1))

        local st1 = sched.step()
        assert(st1.ran == 2, "must enforce max_tasks_per_tick=2")
        assert(table.concat(trace, ",") == "A1,B1")

        sched.run(20)
        assert(table.concat(trace, ",") == "A1,B1,C1,A2,B2")
        assert(sched.ready_count() == 0)
    end)
end

function T.time_budget_stops_tick_early()
    with_mock({ tick_budget_ms = 20, max_tasks_per_tick = 10 }, function(m)
        local ran = 0
        for i = 1, 5 do
            sched.enqueue({
                id = i,
                run = function(self)
                    ran = ran + 1
                    m.mock.advance(15)
                    self.state = "ZOMBIE"
                end,
            })
        end
        local st = sched.step()
        -- Task 1 takes 15ms (<20ms), task 2 takes 15ms (total 30ms >= 20ms) -> stops after 2.
        assert(st.ran == 2 and ran == 2, "expected 2 tasks within 20ms budget, got " .. ran)
        assert(sched.ready_count() == 3)
    end)
end

function T.sleep_ms_uses_virtual_time_without_busy_wait()
    with_mock({}, function(m)
        local t_start = m.epoch_ms()
        local woke_at = nil
        local stage = 0
        sched.enqueue({
            id = "sleeper",
            run = function(self)
                stage = stage + 1
                if stage == 1 then
                    sched.sleep_ms(self, 250)
                else
                    woke_at = m.epoch_ms()
                    self.state = "ZOMBIE"
                end
            end,
        })
        sched.run(10)
        assert(woke_at == t_start + 250,
            "expected wakeup at +250ms, got +" .. tostring(woke_at and (woke_at - t_start)))
    end)
end

function T.waitq_block_wakeup_and_timeout()
    with_mock({}, function()
        local wq = waitq.new("io")
        local reasons = {}

        local t1 = {
            id = "woken",
            run = function(self)
                if not self._blocked then
                    self._blocked = true
                    sched.block(self, wq, 500)
                else
                    reasons.t1 = self.wake_reason
                    self.state = "ZOMBIE"
                end
            end,
        }
        local t2 = {
            id = "timedout",
            run = function(self)
                if not self._blocked then
                    self._blocked = true
                    sched.block(self, wq, 100)
                else
                    reasons.t2 = self.wake_reason
                    self.state = "ZOMBIE"
                end
            end,
        }
        sched.enqueue(t1)
        sched.enqueue(t2)

        -- Wake t1 via event after 50ms; t2 should time out at 100ms.
        timer.after(50, function()
            wq:wake_one("data_ready")
        end)

        sched.run(20)
        assert(reasons.t1 == "data_ready", "t1 should wake from waitq")
        assert(reasons.t2 == errno.ETIMEDOUT, "t2 should wake with ETIMEDOUT")
        assert(wq:is_empty() and timer.count() == 0)
    end)
end

function T.crashing_task_is_isolated()
    with_mock({}, function()
        local survivor_ran = false
        sched.enqueue({
            id = "crasher",
            run = function()
                error("kaboom")
            end,
        })
        sched.enqueue({
            id = "survivor",
            run = function(self)
                survivor_ran = true
                self.state = "ZOMBIE"
            end,
        })
        sched.run(10)
        assert(survivor_ran == true)
        local entries = log.read()
        local found = false
        for _, e in ipairs(entries) do
            if e.level == log.ERR and e.msg:find("kaboom", 1, true) then
                found = true
            end
        end
        assert(found, "task crash must be logged")
    end)
end

return T
