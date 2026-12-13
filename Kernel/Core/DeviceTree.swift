/// A flattened device tree (the Devicetree Specification v0.4, chapter 5),
/// the description of the machine a boot loader passes on aarch64.
///
/// Every offset and length in the blob is checked before it's read, so a
/// corrupt device tree is reported as an error rather than read out of
/// bounds. Nothing here allocates: names and values are views into the blob.
struct DeviceTree {
    /// The largest device tree accepted. Linux's arm64 boot protocol
    /// (Documentation/arch/arm64/booting.rst) caps it at 2 MiB.
    static let maximumSize = 2 * 1024 * 1024

    /// The newest format version this reader understands. A blob whose
    /// last compatible version is newer can't be read safely.
    static let supportedVersion: UInt32 = 17

    // Header fields, as byte offsets (section 5.2).
    private static let headerSize = 40
    private static let magic: UInt32 = 0xD00D_FEED

    // Structure block tokens (section 5.4.1).
    private static let beginNodeToken: UInt32 = 0x1
    private static let endNodeToken: UInt32 = 0x2
    private static let propertyToken: UInt32 = 0x3
    private static let nopToken: UInt32 = 0x4
    private static let endToken: UInt32 = 0x9

    /// Deep enough for any real tree, and keeps a corrupt one from nesting
    /// forever.
    private static let maximumDepth = 32

    private let blob: UnsafeRawBufferPointer
    private let structure: Range<Int>
    private let strings: Range<Int>
    private let reservationBlock: Int

    /// Reads the device tree at `address`, where a boot loader put it.
    /// `readable` is the memory the kernel can read without faulting; a
    /// tree that isn't wholly inside it is refused before it's read.
    init(address: UInt, readable: Range<UInt>) throws(DeviceTreeError) {
        guard address != 0 else {
            throw .missing
        }
        guard address % 8 == 0 else {
            throw .misaligned
        }
        guard Self.fits(address, count: UInt(Self.headerSize), in: readable) else {
            throw .outOfReach
        }
        let header = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: Self.headerSize)
        guard Self.read32(header, at: 0) == Self.magic else {
            throw .badMagic
        }
        let totalSize = Int(Self.read32(header, at: 4))
        guard totalSize <= Self.maximumSize else {
            throw .tooLarge
        }
        guard Self.fits(address, count: UInt(totalSize), in: readable) else {
            throw .outOfReach
        }
        try self.init(UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: totalSize))
    }

    /// Whether `count` bytes from `address` lie inside `range`, without
    /// overflowing.
    fileprivate static func fits(_ address: UInt, count: UInt, in range: Range<UInt>) -> Bool {
        address >= range.lowerBound && address < range.upperBound && count <= range.upperBound - address
    }

    /// Reads the device tree in `blob`, which may be longer than the tree.
    init(_ blob: UnsafeRawBufferPointer) throws(DeviceTreeError) {
        guard blob.count >= Self.headerSize else {
            throw .truncated
        }
        guard Self.read32(blob, at: 0) == Self.magic else {
            throw .badMagic
        }
        let totalSize = Int(Self.read32(blob, at: 4))
        guard totalSize <= Self.maximumSize else {
            throw .tooLarge
        }
        guard totalSize >= Self.headerSize, totalSize <= blob.count else {
            throw .truncated
        }

        // Version 17 added size_dt_struct, which the walk needs to stay in
        // bounds, so older versions are refused as well as newer ones.
        let version = Self.read32(blob, at: 20)
        let lastCompatibleVersion = Self.read32(blob, at: 24)
        guard version >= Self.supportedVersion, lastCompatibleVersion <= Self.supportedVersion else {
            throw .unsupportedVersion
        }

        let structureOffset = Int(Self.read32(blob, at: 8))
        let stringsOffset = Int(Self.read32(blob, at: 12))
        let reservationOffset = Int(Self.read32(blob, at: 16))
        let stringsSize = Int(Self.read32(blob, at: 32))
        let structureSize = Int(Self.read32(blob, at: 36))
        guard structureOffset % 4 == 0,
            structureSize % 4 == 0,
            structureOffset >= Self.headerSize,
            structureOffset + structureSize <= totalSize,
            stringsOffset >= Self.headerSize,
            stringsOffset + stringsSize <= totalSize,
            reservationOffset % 8 == 0,
            reservationOffset >= Self.headerSize,
            reservationOffset < totalSize
        else {
            throw .malformed
        }

        self.blob = UnsafeRawBufferPointer(rebasing: blob[0..<totalSize])
        structure = structureOffset..<(structureOffset + structureSize)
        strings = stringsOffset..<(stringsOffset + stringsSize)
        reservationBlock = reservationOffset
    }

    /// The memory the device tree says is in use: the blob itself, each
    /// entry in the memory reservation block (section 5.3), and the `reg`
    /// of each child of `/reserved-memory` (section 3.5.4). Children with
    /// only a `size` ask the operating system to choose a place for them;
    /// they have no place yet, so they're left out.
    func reservations() throws(DeviceTreeError) -> ReservationList {
        var list = ReservationList()
        if let start = blob.baseAddress {
            let address = UInt(bitPattern: start)
            guard address <= UInt.max - UInt(blob.count),
                list.append(MemoryRange(start: address, size: UInt(blob.count)), "device tree")
            else {
                throw .rangeOverflows
            }
        }

        // Each entry is a big-endian 64-bit address and size, ending with
        // an entry of two zeros.
        var offset = reservationBlock
        while true {
            guard offset <= blob.count - 16 else {
                throw .malformed
            }
            let address = Self.readCells(blob, at: offset, count: 2)
            let size = Self.readCells(blob, at: offset + 8, count: 2)
            offset += 16
            if address == 0 && size == 0 {
                break
            }
            try Self.reserve(address, size, "device tree /memreserve/", in: &list)
        }

        var inReservedMemory = false
        var cells = Cells()
        var reg: UnsafeRawBufferPointer?
        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .beginNode(let name) where depth == 1:
                inReservedMemory = equals(name, "reserved-memory")
            case .property(let name, let value) where depth == 1 && inReservedMemory:
                try cells.read(name, value)
                // An empty ranges means the children's addresses are the
                // CPU's; anything else would need translating.
                if equals(name, "ranges"), value.count != 0 {
                    throw .unsupportedReservedMemory
                }
            case .endNode where depth == 1:
                inReservedMemory = false
            case .beginNode where depth == 2 && inReservedMemory:
                reg = nil
            case .property(let name, let value) where depth == 2 && inReservedMemory:
                if equals(name, "reg") {
                    reg = value
                }
            case .endNode where depth == 2 && inReservedMemory:
                if let reg {
                    try Self.forEachRange(in: reg, cells) { (range: MemoryRange) throws(DeviceTreeError) in
                        try Self.reserve(UInt64(range.start), UInt64(range.size), "device tree /reserved-memory", in: &list)
                    }
                }
            default:
                break
            }
        }
        return list
    }

    private static func reserve(
        _ address: UInt64,
        _ size: UInt64,
        _ reason: StaticString,
        in list: inout ReservationList,
    ) throws(DeviceTreeError) {
        guard address <= UInt64(UInt.max) - size else {
            throw .rangeOverflows
        }
        guard list.append(MemoryRange(start: UInt(address), size: UInt(size)), reason) else {
            throw .tooManyReservations
        }
    }

    /// The usable RAM: every range in the `reg` of each `memory` node under
    /// the root (section 3.4). Ranges of size zero are left out.
    func memory() throws(DeviceTreeError) -> MemoryMap {
        var cells = Cells()
        var map = MemoryMap()
        var isMemory = false
        var reg: UnsafeRawBufferPointer?

        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .property(let name, let value) where depth == 0:
                try cells.read(name, value)
            case .beginNode where depth == 1:
                isMemory = false
                reg = nil
            case .property(let name, let value) where depth == 1:
                if equals(name, "device_type") {
                    isMemory = equals(stringValue(value), "memory")
                } else if equals(name, "reg") {
                    reg = value
                }
            case .endNode where depth == 1:
                if isMemory, let reg {
                    try Self.forEachRange(in: reg, cells) { (range: MemoryRange) throws(DeviceTreeError) in
                        guard map.append(range) else {
                            throw .tooManyMemoryRanges
                        }
                    }
                }
            default:
                break
            }
        }

        guard map.count > 0 else {
            throw .noMemory
        }
        return map
    }

    /// The cores under `/cpus` (section 3.7): each child whose
    /// `device_type` is `cpu` and whose `status`, if it has one, is
    /// `okay`, by the MPIDR_EL1 affinity in its `reg`, which `/cpus`'s
    /// `#address-cells` sizes. `boot` is the hardware ID of the core the
    /// kernel booted on, which must be among them.
    func cores(boot: UInt) throws(DeviceTreeError) -> CoreList {
        var list = CoreList(boot: boot)
        var inCPUs = false
        var addressCells: UInt32 = 2
        var isCPU = false
        var isUsable = true
        var reg: UnsafeRawBufferPointer?

        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .beginNode(let name) where depth == 1:
                inCPUs = equals(name, "cpus")
            case .property(let name, let value) where depth == 1 && inCPUs:
                if equals(name, "#address-cells") {
                    addressCells = try Self.cell(value)
                }
            case .endNode where depth == 1:
                inCPUs = false
            case .beginNode where depth == 2 && inCPUs:
                isCPU = false
                isUsable = true
                reg = nil
            case .property(let name, let value) where depth == 2 && inCPUs:
                if equals(name, "device_type") {
                    isCPU = equals(stringValue(value), "cpu")
                } else if equals(name, "status") {
                    let status = stringValue(value)
                    isUsable = equals(status, "okay") || equals(status, "ok")
                } else if equals(name, "reg") {
                    reg = value
                }
            case .endNode where depth == 2 && inCPUs:
                guard isCPU, isUsable else {
                    break
                }
                // A core's reg is its MPIDR affinity, one or two cells, with
                // no size (section 3.8, #size-cells is 0 under /cpus).
                guard (1...2).contains(addressCells) else {
                    throw .unsupportedCoreCells
                }
                guard let reg, reg.count == Int(addressCells) * 4 else {
                    throw .malformed
                }
                guard list.append(UInt(Self.readCells(reg, at: 0, count: addressCells))) else {
                    throw .duplicateCore
                }
            default:
                break
            }
        }

        guard list.listed > 0 else {
            throw .noCores
        }
        guard list.hasBoot else {
            throw .bootCoreNotListed
        }
        return list
    }

    /// The device `/chosen`'s `stdout-path` names (section 3.6), which the
    /// boot loader means for the console.
    ///
    /// The path has to be a full path to a child of the root, which is how
    /// QEMU writes it. An alias, or a node on a bus whose addresses need
    /// translating through `ranges`, is reported as unsupported rather than
    /// read wrong.
    func console() throws(DeviceTreeError) -> Device {
        let path = try stdoutPath()
        guard path.count > 1, path[0] == UInt8(ascii: "/") else {
            throw path.count > 0 && path[0] != UInt8(ascii: "/") ? .consoleIsAlias : .consoleNotFound
        }
        let nodeName = UnsafeRawBufferPointer(rebasing: path[1...])
        guard !nodeName.contains(UInt8(ascii: "/")) else {
            throw .consoleNotOnRoot
        }

        guard let (node, cells) = try rootChild(where: { node in equals(node.name, nodeName) }) else {
            throw .consoleNotFound
        }
        guard let reg = node.reg, let device = try Self.device(reg: reg, cells, node) else {
            throw .consoleHasNoAddress
        }
        return device
    }

    /// The interrupt controller the root's `interrupt-parent` names
    /// (section 2.4), which every device without one of its own uses.
    ///
    /// It has to be a child of the root, which is where QEMU puts its GIC,
    /// with at least two register ranges, as a GICv2's distributor and CPU
    /// interface are.
    func interruptController() throws(DeviceTreeError) -> Device {
        guard let phandle = try rootInterruptParent() else {
            throw .noInterruptParent
        }
        guard let (node, cells) = try rootChild(where: { node in node.phandle == phandle }) else {
            throw .interruptControllerNotFound
        }
        guard let reg = node.reg, let device = try Self.device(reg: reg, cells, node),
              device.secondRegisters != nil else {
            throw .interruptControllerHasNoAddress
        }
        return device
    }

    /// The root's `interrupt-parent` phandle, if it has one.
    private func rootInterruptParent() throws(DeviceTreeError) -> UInt32? {
        var phandle: UInt32?
        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            if case .property(let name, let value) = event, depth == 0, equals(name, "interrupt-parent") {
                phandle = try Self.cell(value)
            }
        }
        return phandle
    }

    /// What `rootChild(where:)` passes on about a child of the root.
    private struct Node {
        var name = UnsafeRawBufferPointer(start: nil, count: 0)
        var reg: UnsafeRawBufferPointer?
        var compatible = UnsafeRawBufferPointer(start: nil, count: 0)
        var phandle: UInt32?
        var interrupts: UnsafeRawBufferPointer?
        var interruptParent: UInt32?
        var interruptCells: UInt32?
    }

    /// The first child of the root that `matches` accepts, and the root's
    /// cells, which its `reg` uses, or nil if none does.
    private func rootChild(where matches: (Node) -> Bool) throws(DeviceTreeError) -> (Node, Cells)? {
        var cells = Cells()
        var current = Node()
        var found: Node?

        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .property(let name, let value) where depth == 0:
                try cells.read(name, value)
            case .beginNode(let name) where depth == 1:
                current = Node(name: name)
            case .property(let name, let value) where depth == 1 && found == nil:
                if equals(name, "reg") {
                    current.reg = value
                } else if equals(name, "compatible") {
                    current.compatible = value
                } else if equals(name, "phandle") {
                    current.phandle = try Self.cell(value)
                } else if equals(name, "interrupts") {
                    current.interrupts = value
                } else if equals(name, "interrupt-parent") {
                    current.interruptParent = try Self.cell(value)
                } else if equals(name, "#interrupt-cells") {
                    current.interruptCells = try Self.cell(value)
                }
            case .endNode where depth == 1:
                if found == nil, matches(current) {
                    found = current
                }
            default:
                break
            }
        }

        guard let found else {
            return nil
        }
        return (found, cells)
    }

    /// A device from its node's `reg` and other properties, or nil if
    /// `reg` holds no range.
    private static func device(
        reg: UnsafeRawBufferPointer,
        _ cells: Cells,
        _ node: Node,
    ) throws(DeviceTreeError) -> Device? {
        var first: MemoryRange?
        var second: MemoryRange?
        try forEachRange(in: reg, cells) { (range: MemoryRange) throws(DeviceTreeError) in
            if first == nil {
                first = range
            } else if second == nil {
                second = range
            }
        }
        guard let first else {
            return nil
        }
        return Device(
            address: first.start,
            size: first.size,
            secondRegisters: second,
            phandle: node.phandle,
            interrupts: node.interrupts,
            interruptParent: node.interruptParent,
            interruptCells: node.interruptCells,
            compatible: node.compatible,
        )
    }

    /// A device's first two register ranges, its `compatible` list, and
    /// what the reader needs of its interrupts.
    struct Device {
        let address: UInt
        let size: UInt
        /// The second range in its `reg`, if it has one.
        let secondRegisters: MemoryRange?
        let phandle: UInt32?
        /// Its `interrupts` property, in its interrupt parent's format.
        let interrupts: UnsafeRawBufferPointer?
        /// Its own `interrupt-parent`, if it names one rather than using
        /// the root's.
        let interruptParent: UInt32?
        /// For an interrupt controller, how many cells its children's
        /// `interrupts` take for each interrupt.
        let interruptCells: UInt32?
        fileprivate let compatible: UnsafeRawBufferPointer

        /// Whether `name` is one of the strings in the device's
        /// `compatible` property (section 2.3.1).
        func isCompatible(with name: StaticString) -> Bool {
            var start = 0
            for index in 0..<compatible.count where compatible[index] == 0 {
                if equals(UnsafeRawBufferPointer(rebasing: compatible[start..<index]), name) {
                    return true
                }
                start = index + 1
            }
            return false
        }
    }

    // MARK: - Reading the structure block

    private enum Event {
        case beginNode(name: UnsafeRawBufferPointer)
        case endNode
        case property(name: UnsafeRawBufferPointer, value: UnsafeRawBufferPointer)
    }

    /// The root's `#address-cells` and `#size-cells`, with the defaults of
    /// section 2.3.5. FDT puts a node's properties before its children
    /// (section 5.4.2), so they're known before any child is read.
    private struct Cells {
        var address: UInt32 = 2
        var size: UInt32 = 1

        mutating func read(_ name: UnsafeRawBufferPointer, _ value: UnsafeRawBufferPointer) throws(DeviceTreeError) {
            if equals(name, "#address-cells") {
                address = try DeviceTree.cell(value)
            } else if equals(name, "#size-cells") {
                size = try DeviceTree.cell(value)
            }
        }
    }

    private func stdoutPath() throws(DeviceTreeError) -> UnsafeRawBufferPointer {
        var inChosen = false
        var path: UnsafeRawBufferPointer?
        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .beginNode(let name) where depth == 1:
                inChosen = equals(name, "chosen")
            case .property(let name, let value) where depth == 1 && inChosen:
                if equals(name, "stdout-path") {
                    path = stringValue(value)
                }
            case .endNode where depth == 1:
                inChosen = false
            default:
                break
            }
        }
        guard let path else {
            throw .noConsole
        }
        // Anything after a colon is options for the device, such as a baud
        // rate (section 3.6).
        let end = path.firstIndex(of: UInt8(ascii: ":")) ?? path.count
        return UnsafeRawBufferPointer(rebasing: path[0..<end])
    }

    /// Calls `visit` for each node and property in order, with the depth of
    /// the node (the root's is 0). Throws `.malformed` if the structure
    /// block doesn't nest properly or runs past its end.
    private func walk(_ visit: (Event, Int) throws(DeviceTreeError) -> Void) throws(DeviceTreeError) {
        var offset = structure.lowerBound
        var depth = -1
        var rootClosed = false

        while true {
            let token = try structureWord(at: offset)
            offset += 4
            switch token {
            case Self.beginNodeToken:
                guard !rootClosed, depth + 1 < Self.maximumDepth else {
                    throw .malformed
                }
                let name = try string(at: offset, in: structure)
                offset = Self.alignedTo4(offset + name.count + 1)
                depth += 1
                try visit(.beginNode(name: name), depth)
            case Self.endNodeToken:
                guard depth >= 0 else {
                    throw .malformed
                }
                try visit(.endNode, depth)
                depth -= 1
                rootClosed = depth < 0
            case Self.propertyToken:
                guard depth >= 0 else {
                    throw .malformed
                }
                let length = Int(try structureWord(at: offset))
                let nameOffset = Int(try structureWord(at: offset + 4))
                offset += 8
                guard length <= structure.upperBound - offset else {
                    throw .malformed
                }
                let value = UnsafeRawBufferPointer(rebasing: blob[offset..<(offset + length)])
                let name = try string(at: strings.lowerBound + nameOffset, in: strings)
                offset = Self.alignedTo4(offset + length)
                try visit(.property(name: name, value: value), depth)
            case Self.nopToken:
                continue
            case Self.endToken:
                guard rootClosed else {
                    throw .malformed
                }
                return
            default:
                throw .malformed
            }
        }
    }

    private func structureWord(at offset: Int) throws(DeviceTreeError) -> UInt32 {
        guard offset >= structure.lowerBound, offset <= structure.upperBound - 4 else {
            throw .malformed
        }
        return Self.read32(blob, at: offset)
    }

    /// The NUL-terminated string at `offset`, without its NUL. It must end
    /// inside `block`.
    private func string(at offset: Int, in block: Range<Int>) throws(DeviceTreeError) -> UnsafeRawBufferPointer {
        guard offset >= block.lowerBound, offset < block.upperBound else {
            throw .malformed
        }
        var end = offset
        while blob[end] != 0 {
            end += 1
            guard end < block.upperBound else {
                throw .malformed
            }
        }
        return UnsafeRawBufferPointer(rebasing: blob[offset..<end])
    }

    // MARK: - Reading values

    /// Passes each (address, size) pair in a `reg` value to `body`, leaving
    /// out ranges of size zero.
    private static func forEachRange(
        in reg: UnsafeRawBufferPointer,
        _ cells: Cells,
        _ body: (MemoryRange) throws(DeviceTreeError) -> Void
    ) throws(DeviceTreeError) {
        // Wider than two cells can't fit a 64-bit address, and Osmium
        // doesn't use a size of zero cells, which only bus children have.
        guard (1...2).contains(cells.address), (1...2).contains(cells.size) else {
            throw .unsupportedCells
        }
        let entrySize = Int(cells.address + cells.size) * 4
        guard reg.count % entrySize == 0 else {
            throw .malformed
        }
        var offset = 0
        while offset < reg.count {
            let start = readCells(reg, at: offset, count: cells.address)
            let size = readCells(reg, at: offset + Int(cells.address) * 4, count: cells.size)
            offset += entrySize
            guard size > 0 else {
                continue
            }
            guard start <= UInt64(UInt.max) - size else {
                throw .rangeOverflows
            }
            try body(MemoryRange(start: UInt(start), size: UInt(size)))
        }
    }

    /// A property holding one 32-bit cell.
    private static func cell(_ value: UnsafeRawBufferPointer) throws(DeviceTreeError) -> UInt32 {
        guard value.count == 4 else {
            throw .malformed
        }
        return read32(value, at: 0)
    }

    private static func readCells(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: UInt32) -> UInt64 {
        var value: UInt64 = 0
        for index in 0..<Int(count) {
            value = value << 32 | UInt64(read32(bytes, at: offset + index * 4))
        }
        return value
    }

    /// Reads a big-endian 32-bit value one byte at a time, which works at
    /// any alignment, even with the MMU off. The caller checks the bounds.
    private static func read32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    private static func alignedTo4(_ offset: Int) -> Int {
        (offset + 3) & ~3
    }
}

/// What's wrong with a device tree, or what Osmium can't read in it.
enum DeviceTreeError: Error, Equatable {
    case missing
    case misaligned
    case badMagic
    case tooLarge
    case truncated
    case unsupportedVersion
    case malformed
    case unsupportedCells
    case rangeOverflows
    case noMemory
    case tooManyMemoryRanges
    case noConsole
    case consoleIsAlias
    case consoleNotOnRoot
    case consoleNotFound
    case consoleHasNoAddress
    case consoleNotCompatible
    case unsupportedReservedMemory
    case tooManyReservations
    case outOfReach
    case consoleOutOfReach
    case noInterruptParent
    case interruptControllerNotFound
    case interruptControllerHasNoAddress
    case interruptControllerNotCompatible
    case interruptControllerOutOfReach
    case consoleHasNoInterrupt
    case consoleInterruptParentUnsupported
    case unsupportedInterruptCells
    case consoleInterruptUnsupported
    case noCores
    case unsupportedCoreCells
    case duplicateCore
    case bootCoreNotListed

    var message: StaticString {
        switch self {
        case .missing: "The boot loader passed no device tree."
        case .misaligned: "Its address isn't 8-byte aligned."
        case .badMagic: "It doesn't start with the magic number 0xd00dfeed."
        case .tooLarge: "Its header says it's larger than 2 MiB."
        case .truncated: "It's shorter than its header says."
        case .unsupportedVersion: "Its format isn't compatible with version 17."
        case .malformed: "Its structure block is malformed."
        case .unsupportedCells: "The root's #address-cells or #size-cells isn't 1 or 2."
        case .rangeOverflows: "A range runs past the end of the address space."
        case .noMemory: "It has no memory node with a usable range."
        case .tooManyMemoryRanges: "It has more than 16 memory ranges."
        case .noConsole: "/chosen has no stdout-path."
        case .consoleIsAlias: "/chosen's stdout-path is an alias, which Osmium doesn't resolve."
        case .consoleNotOnRoot: "The stdout-path node isn't a child of the root, and Osmium doesn't translate bus addresses."
        case .consoleNotFound: "No node matches /chosen's stdout-path."
        case .consoleHasNoAddress: "The stdout-path node has no reg property."
        case .consoleNotCompatible: "The stdout-path device isn't one Osmium has a driver for."
        case .unsupportedReservedMemory: "/reserved-memory has a non-empty ranges, which Osmium doesn't translate."
        case .tooManyReservations: "It reserves more than 16 ranges, counting itself."
        case .outOfReach: "It isn't inside the memory the kernel maps at boot."
        case .consoleOutOfReach: "The console's registers aren't inside the device memory the kernel maps at boot."
        case .noInterruptParent: "The root has no interrupt-parent, so there's no interrupt controller."
        case .interruptControllerNotFound: "No child of the root matches the root's interrupt-parent."
        case .interruptControllerHasNoAddress: "The interrupt controller's reg doesn't have two ranges, for a GICv2's distributor and CPU interface."
        case .interruptControllerNotCompatible: "The interrupt controller isn't a GICv2, the only one Osmium has a driver for."
        case .interruptControllerOutOfReach: "The interrupt controller's registers aren't inside the device memory the kernel maps at boot."
        case .consoleHasNoInterrupt: "The stdout-path node has no interrupts property, so it can't say when input arrives."
        case .consoleInterruptParentUnsupported: "The stdout-path node names an interrupt-parent other than the root's, which Osmium doesn't follow."
        case .unsupportedInterruptCells: "The interrupt controller's #interrupt-cells isn't 3, as a GIC's are."
        case .consoleInterruptUnsupported: "The console's interrupt isn't a GIC shared peripheral interrupt, triggered on a rising edge or a high level."
        case .noCores: "/cpus lists no usable core."
        case .unsupportedCoreCells: "/cpus's #address-cells isn't 1 or 2."
        case .duplicateCore: "/cpus lists the same core twice."
        case .bootCoreNotListed: "/cpus doesn't list the core the kernel booted on."
        }
    }
}

/// A GIC interrupt a device raises, from its `interrupts` property.
struct DeviceInterrupt: Equatable {
    /// The GIC's interrupt ID.
    let id: UInt32
    /// Whether it's raised on a rising edge, rather than for as long as
    /// the line is high.
    let isEdgeTriggered: Bool
}

/// What a device tree says the machine has.
struct MachineDescription {
    let memory: BootMemory
    /// The console's register address.
    let consoleAddress: UInt
    /// The interrupt the console raises.
    let consoleInterrupt: DeviceInterrupt
    /// The interrupt controller's first two register ranges: a GICv2's
    /// distributor and CPU interface.
    let interruptController: (first: MemoryRange, second: MemoryRange)
    /// The cores, the one the kernel booted on first.
    let cores: CoreList
}

/// What the boot needs from a device tree, and where the kernel can reach.
struct MachineRequirements {
    /// The `compatible` string of the only UART the kernel can drive.
    let console: StaticString
    /// The `compatible` string of the only interrupt controller the kernel
    /// can drive.
    let interruptController: StaticString
    /// The memory the kernel can read the tree from.
    let readable: Range<UInt>
    /// The device memory the console's and the interrupt controller's
    /// registers must be inside.
    let devices: Range<UInt>
    /// The hardware ID of the core the kernel booted on.
    let bootCore: UInt
}

/// Reads the memory, what's reserved, the console, the interrupt
/// controller, and the cores from the device tree at `address`.
func readMachine(deviceTreeAt address: UInt, _ requirements: MachineRequirements) throws(DeviceTreeError) -> MachineDescription {
    let tree = try DeviceTree(address: address, readable: requirements.readable)
    let console = try tree.console()
    guard console.isCompatible(with: requirements.console) else {
        throw .consoleNotCompatible
    }
    guard console.size > 0, DeviceTree.fits(console.address, count: console.size, in: requirements.devices) else {
        throw .consoleOutOfReach
    }
    let controller = try tree.interruptController()
    guard controller.isCompatible(with: requirements.interruptController) else {
        throw .interruptControllerNotCompatible
    }
    let first = MemoryRange(start: controller.address, size: controller.size)
    guard let second = controller.secondRegisters,
          DeviceTree.fits(first.start, count: first.size, in: requirements.devices),
          DeviceTree.fits(second.start, count: second.size, in: requirements.devices) else {
        throw .interruptControllerOutOfReach
    }
    let interrupt = try consoleInterrupt(console, controller)
    let memory = BootMemory(ram: try tree.memory(), reserved: try tree.reservations())
    return MachineDescription(
        memory: memory,
        consoleAddress: console.address,
        consoleInterrupt: interrupt,
        interruptController: (first, second),
        cores: try tree.cores(boot: requirements.bootCore),
    )
}

/// The first interrupt in `console`'s `interrupts`, read as the GIC
/// binding has it: three cells of type (0 for a shared peripheral
/// interrupt), number, and flags, whose low four bits are the trigger
/// (1 for a rising edge, 4 for a high level).
private func consoleInterrupt(
    _ console: DeviceTree.Device,
    _ controller: DeviceTree.Device,
) throws(DeviceTreeError) -> DeviceInterrupt {
    guard let interrupts = console.interrupts, interrupts.count >= 12 else {
        throw .consoleHasNoInterrupt
    }
    if let parent = console.interruptParent, parent != controller.phandle {
        throw .consoleInterruptParentUnsupported
    }
    guard controller.interruptCells == 3 else {
        throw .unsupportedInterruptCells
    }
    let cell = { (index: Int) -> UInt32 in
        var value: UInt32 = 0
        for byte in 0..<4 {
            value = value << 8 | UInt32(interrupts[index * 4 + byte])
        }
        return value
    }
    let type = cell(0)
    let number = cell(1)
    let trigger = cell(2) & 0xF
    // Shared peripheral interrupts are IDs 32 to 1019.
    guard type == 0, number < 988, trigger == 1 || trigger == 4 else {
        throw .consoleInterruptUnsupported
    }
    return DeviceInterrupt(id: number + 32, isEdgeTriggered: trigger == 1)
}

/// Reads the machine as `readMachine` does, and panics, saying why, if it
/// can't.
func describeMachine(deviceTreeAt address: UInt, _ requirements: MachineRequirements) -> MachineDescription {
    do throws(DeviceTreeError) {
        return try readMachine(deviceTreeAt: address, requirements)
    } catch {
        panic("Can't read the device tree.") {
            Console.write("  ")
            Console.write(error.message)
            Console.write("\n  device tree at ")
            Console.write(hex: address)
            Console.write("\n")
        }
    }
}

/// Whether `bytes` holds exactly the text of `text`.
private func equals(_ bytes: UnsafeRawBufferPointer, _ text: StaticString) -> Bool {
    text.withUTF8Buffer { expected in
        equals(bytes, UnsafeRawBufferPointer(expected))
    }
}

private func equals(_ bytes: UnsafeRawBufferPointer, _ other: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count == other.count else {
        return false
    }
    for index in 0..<bytes.count where bytes[index] != other[index] {
        return false
    }
    return true
}

/// A string property's text, up to its first NUL.
private func stringValue(_ value: UnsafeRawBufferPointer) -> UnsafeRawBufferPointer {
    let end = value.firstIndex(of: 0) ?? value.count
    return UnsafeRawBufferPointer(rebasing: value[0..<end])
}
