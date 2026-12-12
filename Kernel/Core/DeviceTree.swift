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

    /// Reads the device tree at `address`, where a boot loader put it.
    init(address: UInt) throws(DeviceTreeError) {
        guard address != 0 else {
            throw .missing
        }
        guard address % 8 == 0 else {
            throw .misaligned
        }
        let header = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: Self.headerSize)
        guard Self.read32(header, at: 0) == Self.magic else {
            throw .badMagic
        }
        let totalSize = Int(Self.read32(header, at: 4))
        guard totalSize <= Self.maximumSize else {
            throw .tooLarge
        }
        try self.init(UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: address), count: totalSize))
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
        let stringsSize = Int(Self.read32(blob, at: 32))
        let structureSize = Int(Self.read32(blob, at: 36))
        guard structureOffset % 4 == 0,
            structureSize % 4 == 0,
            structureOffset >= Self.headerSize,
            structureOffset + structureSize <= totalSize,
            stringsOffset >= Self.headerSize,
            stringsOffset + stringsSize <= totalSize
        else {
            throw .malformed
        }

        self.blob = UnsafeRawBufferPointer(rebasing: blob[0..<totalSize])
        structure = structureOffset..<(structureOffset + structureSize)
        strings = stringsOffset..<(stringsOffset + stringsSize)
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

        var cells = Cells()
        var found = false
        var inNode = false
        var reg: UnsafeRawBufferPointer?
        var compatible = UnsafeRawBufferPointer(start: nil, count: 0)

        try walk { (event: Event, depth: Int) throws(DeviceTreeError) in
            switch event {
            case .property(let name, let value) where depth == 0:
                try cells.read(name, value)
            case .beginNode(let name) where depth == 1:
                inNode = !found && equals(name, nodeName)
                found = found || inNode
            case .property(let name, let value) where depth == 1 && inNode:
                if equals(name, "reg") {
                    reg = value
                } else if equals(name, "compatible") {
                    compatible = value
                }
            case .endNode where depth == 1:
                inNode = false
            default:
                break
            }
        }

        guard found else {
            throw .consoleNotFound
        }
        guard let reg else {
            throw .consoleHasNoAddress
        }
        var first: MemoryRange?
        try Self.forEachRange(in: reg, cells) { (range: MemoryRange) throws(DeviceTreeError) in
            if first == nil {
                first = range
            }
        }
        guard let first else {
            throw .consoleHasNoAddress
        }
        return Device(address: first.start, size: first.size, compatible: compatible)
    }

    /// A device's first register range, and its `compatible` list.
    struct Device {
        let address: UInt
        let size: UInt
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
        }
    }
}

/// What a device tree says the machine has.
struct MachineDescription {
    let memory: MemoryMap
    /// The console's register address.
    let consoleAddress: UInt
}

/// Reads the memory and the console from the device tree at `address`, and
/// panics, saying why, if it can't. `console` is the `compatible` string of
/// the only UART the caller can drive.
func describeMachine(deviceTreeAt address: UInt, console compatible: StaticString) -> MachineDescription {
    do throws(DeviceTreeError) {
        let tree = try DeviceTree(address: address)
        let console = try tree.console()
        guard console.isCompatible(with: compatible) else {
            throw .consoleNotCompatible
        }
        return MachineDescription(memory: try tree.memory(), consoleAddress: console.address)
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
