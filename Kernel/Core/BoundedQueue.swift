/// A first-in, first-out queue of up to `capacity` items, kept in place,
/// that threads can wait on. Adding never blocks or allocates, so an
/// interrupt handler can add to it, as the serial port's will. Taking
/// blocks the thread until there's an item.
///
/// It's a class so that every thread and handler using it shares one
/// queue, and its identity is what a waiting thread's `WaitReason` names.
/// Making one allocates, so make it before anything adds to it from an
/// interrupt: a global's initializer runs on first use, and an interrupt
/// handler mustn't allocate. A queue with a capacity of 0 is always full.
final class BoundedQueue<let capacity: Int, Element> {
    /// The items, in a ring: the oldest at `first`, and `count` of them
    /// from there, wrapping round. Empty places hold nil, so an item taken
    /// out isn't kept alive.
    private var items = InlineArray<capacity, Element?>(repeating: nil)
    private var first = 0
    private var stored = 0

    init() {}

    /// How many items are waiting to be taken.
    var count: Int {
        withInterruptsDisabled { stored }
    }

    /// Adds `item` after the others, and wakes any thread waiting to take
    /// one. Returns false, and leaves the queue as it was, if it's full.
    /// Safe in an interrupt handler.
    func add(_ item: Element) -> Bool {
        withInterruptsDisabled {
            guard stored < capacity else {
                return false
            }
            items[(first + stored) % capacity] = item
            stored += 1
            // Every waiter wakes and checks again, so an item isn't lost if
            // the one woken first is ended before it runs.
            Threads.wakeAll(.item(ObjectIdentifier(self)))
            return true
        }
    }

    /// Takes the oldest item, blocking the running thread until there is
    /// one. Never call it in an interrupt handler, which would block the
    /// thread it interrupted.
    func take() -> Element {
        withInterruptsDisabled {
            // Checked with interrupts off, so an item added by an interrupt
            // can't land between the check and blocking.
            while stored == 0 {
                Threads.block(.item(ObjectIdentifier(self)))
            }
            guard let item = items[first].take() else {
                panic("A queue lost an item.")
            }
            first = (first + 1) % capacity
            stored -= 1
            return item
        }
    }
}
