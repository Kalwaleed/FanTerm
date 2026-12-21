import CFanSys
import Foundation

public enum SMCError: Error, Equatable, CustomStringConvertible {
    case notAvailable
    case call(key: String, code: Int32)
    case refused(key: String, result: UInt8)
    case wrongType(key: String, found: String, size: Int)

    public var description: String {
        switch self {
        case .notAvailable: return "SMC not available"
        case .call(let key, let code): return "SMC call failed for \(key): \(String(UInt32(bitPattern: code), radix: 16))"
        case .refused(let key, let result): return "SMC refused \(key): result \(result)"
        case .wrongType(let key, let found, let size): return "SMC key \(key) has type \(found), size \(size)"
        }
    }
}

public struct SMCValue: Equatable {
    public let type: String
    public let bytes: [UInt8]
    public init(type: String, bytes: [UInt8]) { self.type = type; self.bytes = bytes }
}

/// The part of the SMC that FanCore needs. Tests use a fake.
public protocol SMCPort {
    func read(_ key: String) throws -> SMCValue
    func write(_ key: String, _ value: SMCValue) throws
}

public func fourCC(_ s: String) -> UInt32 {
    s.utf8.prefix(4).reduce(0) { $0 << 8 | UInt32($1) }
}

public func fourCCString(_ v: UInt32) -> String {
    String(decoding: [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }, as: UTF8.self)
}

public final class SMC: SMCPort {
    private enum Command { static let read: UInt8 = 5, write: UInt8 = 6, keyAt: UInt8 = 8, info: UInt8 = 9 }
    private var connection: io_connect_t = 0
    /// The type and size of a key do not change, so one read is one call after the first.
    private var known: [String: (type: UInt32, size: UInt32)] = [:]

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.notAvailable }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else {
            throw SMCError.notAvailable
        }
    }

    deinit { IOServiceClose(connection) }

    private func call(_ block: inout fan_smc_block, key: String) throws {
        let kr = fan_smc_call(connection, &block)
        guard kr == KERN_SUCCESS else { throw SMCError.call(key: key, code: kr) }
        guard block.result == 0 else { throw SMCError.refused(key: key, result: block.result) }
    }

    private func info(_ key: String) throws -> (type: UInt32, size: UInt32) {
        if let info = known[key] { return info }
        var block = fan_smc_block()
        block.key = fourCC(key)
        block.command = Command.info
        try call(&block, key: key)
        known[key] = (block.dataType, block.dataSize)
        return (block.dataType, block.dataSize)
    }

    /// The type and size of a key, with no read of its value.
    public func type(of key: String) throws -> (type: String, size: Int) {
        let (type, size) = try info(key)
        return (fourCCString(type), Int(size))
    }

    public func read(_ key: String) throws -> SMCValue {
        let (type, size) = try info(key)
        guard size <= 32 else { throw SMCError.wrongType(key: key, found: fourCCString(type), size: Int(size)) }
        var block = fan_smc_block()
        block.key = fourCC(key)
        block.dataSize = size
        block.command = Command.read
        try call(&block, key: key)
        let bytes = withUnsafeBytes(of: block.bytes) { Array($0.prefix(Int(size))) }
        return SMCValue(type: fourCCString(type), bytes: bytes)
    }

    public func write(_ key: String, _ value: SMCValue) throws {
        let (type, size) = try info(key)
        guard fourCCString(type) == value.type, Int(size) == value.bytes.count else {
            throw SMCError.wrongType(key: key, found: fourCCString(type), size: Int(size))
        }
        var block = fan_smc_block()
        block.key = fourCC(key)
        block.dataSize = size
        block.command = Command.write
        withUnsafeMutableBytes(of: &block.bytes) { $0.copyBytes(from: value.bytes) }
        try call(&block, key: key)
    }

    /// Every key name. Read-only. The probe uses it to find temperature sensors.
    public func allKeys() throws -> [String] {
        let count = try read("#KEY").bytes.reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        return (0..<count).compactMap { index in
            var block = fan_smc_block()
            block.command = Command.keyAt
            block.index = index
            guard (try? call(&block, key: "#\(index)")) != nil else { return nil }
            return fourCCString(block.key)
        }
    }
}
