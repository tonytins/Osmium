/// The cores the boot found, each core's number, and the list the readers
/// build. arch.mk boots QEMU with -smp 4.
enum Suite {
    static let name: StaticString = "Cores"

    static func run(_ run: inout TestRun) {
        run.test("the core capacity matches Bridge.h") { context in
            context.expect(Cores.capacity == Int(CORE_CAPACITY), "Cores.capacity is CORE_CAPACITY")
        }
        run.test("the boot finds QEMU's four cores") { context in
            context.expect(Cores.count == 4, "four cores")
            context.expect(Cores.listed == 4, "four listed")
            context.expect(Cores.current == 0, "running on core 0")
            context.expect(Cores.hardwareID(of: 0) == UInt(arch_core_hardware_id()), "core 0 is the one booted on")
            for number in 1..<Cores.count {
                context.expect(Cores.hardwareID(of: number) != Cores.hardwareID(of: 0), "the others are different cores")
            }
        }
        run.test("every core starts") { context in
            context.expect(Cores.runningCount == 4, "four running")
            for number in 0..<Cores.count {
                context.expect(Cores.isRunning(number), "each one")
            }
        }
        run.test("each core counts its own ticks") { context in
            var before = InlineArray<8, UInt>(repeating: 0)
            for number in 0..<Cores.count {
                before[number] = Cores.ticks(of: number)
            }
            Clock.sleep(milliseconds: 100)
            for number in 0..<Cores.count {
                context.expect(Cores.ticks(of: number) > before[number], "it moved on")
            }
        }
        run.test("core stacks' guard pages are named by their core") { context in
            let start = core_stacks_start_address()
            let slot = core_stack_slot_size()
            context.expect(GuardedStack(guardPageHolding: start) == .core(1), "core 1's stack")
            let exceptionGuard = start + slot - core_exception_stack_size() - pageSize
            context.expect(GuardedStack(guardPageHolding: exceptionGuard + 8) == .coreException(1), "core 1's exception stack")
            context.expect(GuardedStack(guardPageHolding: start + 6 * slot) == .core(7), "the last core's stack")
            context.expect(GuardedStack(guardPageHolding: start + pageSize) == nil, "a stack's lowest byte")
            context.expect(GuardedStack(guardPageHolding: exceptionGuard + pageSize) == nil, "an exception stack's lowest byte")
            context.expect(core_stacks_end_address() - start == 7 * slot, "a slot for every core but the first")
        }
        run.test("a core reads back the number it's given") { context in
            let number = withInterruptsDisabled {
                arch_set_core_number(3)
                let number = Cores.current
                arch_set_core_number(0)
                return number
            }
            context.expect(number == 3, "3")
            context.expect(Cores.current == 0, "and 0 again")
        }

        run.test("a core list puts the boot core first") { context in
            var list = CoreList(boot: 7)
            context.expect(list.append(1) && list.append(2), "two others")
            context.expect(list.count == 0, "nothing kept until the boot core is listed")
            context.expect(list.append(7), "the boot core")
            context.expect(list.count == 3 && list.listed == 3, "three cores")
            context.expect(list[0] == 7 && list[1] == 1 && list[2] == 2, "the boot core, then the others in order")
        }
        run.test("a core list refuses a core twice") { context in
            var list = CoreList(boot: 0)
            context.expect(list.append(0) && list.append(1), "two cores")
            context.expect(!list.append(0), "the boot core again")
            context.expect(!list.append(1), "another again")
            context.expect(list.count == 2 && list.listed == 2, "neither counted")
        }
        run.test("a core list keeps as many as the kernel runs on") { context in
            var list = CoreList(boot: 100)
            for id: UInt in 0..<10 {
                _ = list.append(id)
            }
            _ = list.append(100)
            context.expect(list.listed == 11, "every core counted")
            context.expect(list.count == Cores.capacity, "only the capacity kept")
            context.expect(list[0] == 100 && list[1] == 0 && list[7] == 6, "the boot core, and the first others")
        }
    }
}
