@frozen
public struct FontBytes {
    public let bytes: ArraySlice<UInt8>
    @inlinable public var count: Int { bytes.count }

    @inlinable public init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    @inlinable public init(_ bytes: [UInt8]) { self.bytes = bytes[...] }

    @inlinable
    public func uint(_ at: Int, _ size: Int) -> Int? {
        guard at >= 0, at <= count - size else { return nil }
        var value = 0
        for index in bytes.startIndex + at ..< bytes.startIndex + at + size { value = value << 8 | Int(bytes[index]) }
        return value
    }
}
