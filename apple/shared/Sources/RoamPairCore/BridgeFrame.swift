import Compression
import Foundation

public enum BridgeFrameError: Error, Equatable {
  case tooShort
  case unsupportedVersion(UInt8)
  case unknownKind(UInt8)
  case invalidLength(expected: Int, actual: Int)
  case invalidPacket
  case invalidPacketBatch
}

public enum BridgeFrameKind: UInt8, Sendable {
  case ipv4 = 1
  case ipv6 = 2
  case control = 3
  case diagnostic = 4
  case packetBatch = 5
  case flowAcknowledgement = 6
  case compressedPacketBatch = 7
}

public struct BridgeFrame: Sendable, Equatable {
  public static let version: UInt8 = 1
  public static let headerLength = 8
  public static let maximumBatchPayloadLength = 64 * 1024

  public let kind: BridgeFrameKind
  public let sequence: UInt16
  public let payload: Data

  public init(kind: BridgeFrameKind, sequence: UInt16 = 0, payload: Data) {
    self.kind = kind
    self.sequence = sequence
    self.payload = payload
  }

  public func withSequence(_ sequence: UInt16) -> BridgeFrame {
    BridgeFrame(kind: kind, sequence: sequence, payload: payload)
  }

  public static func flowAcknowledgement(for sequence: UInt16) -> BridgeFrame {
    var acknowledgedSequence = sequence.bigEndian
    var payload = Data()
    withUnsafeBytes(of: &acknowledgedSequence) { payload.append(contentsOf: $0) }
    return BridgeFrame(kind: .flowAcknowledgement, payload: payload)
  }

  public var acknowledgedSequence: UInt16? {
    guard kind == .flowAcknowledgement, payload.count == 2 else { return nil }
    return payload.reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
  }

  public static func packet(_ data: Data) throws -> BridgeFrame {
    guard let first = data.first else { throw BridgeFrameError.invalidPacket }
    switch first >> 4 {
    case 4: return BridgeFrame(kind: .ipv4, payload: data)
    case 6: return BridgeFrame(kind: .ipv6, payload: data)
    default: throw BridgeFrameError.invalidPacket
    }
  }

  public static func packetBatches(
    _ packets: [Data],
    maximumPayloadLength: Int = Self.maximumBatchPayloadLength
  ) throws -> [BridgeFrame] {
    guard maximumPayloadLength > 2 else { throw BridgeFrameError.invalidPacketBatch }
    var frames: [BridgeFrame] = []
    var payload = Data()

    for packet in packets {
      _ = try Self.packet(packet)
      guard packet.count <= Int(UInt16.max) else {
        throw BridgeFrameError.invalidPacketBatch
      }
      let encodedLength = 2 + packet.count
      guard encodedLength <= maximumPayloadLength else {
        throw BridgeFrameError.invalidPacketBatch
      }
      if !payload.isEmpty, payload.count + encodedLength > maximumPayloadLength {
        frames.append(packetBatchFrame(payload))
        payload = Data()
      }
      var length = UInt16(packet.count).bigEndian
      withUnsafeBytes(of: &length) { payload.append(contentsOf: $0) }
      payload.append(packet)
    }

    if !payload.isEmpty {
      frames.append(packetBatchFrame(payload))
    }
    return frames
  }

  public func decodedPackets() throws -> [Data] {
    let decodedPayload: Data
    switch kind {
    case .packetBatch:
      decodedPayload = payload
    case .compressedPacketBatch:
      decodedPayload = try Self.decompressPacketBatch(payload)
    default:
      throw BridgeFrameError.invalidPacketBatch
    }
    guard !decodedPayload.isEmpty else { throw BridgeFrameError.invalidPacketBatch }
    var packets: [Data] = []
    var cursor = decodedPayload.startIndex
    while cursor < decodedPayload.endIndex {
      guard decodedPayload.distance(from: cursor, to: decodedPayload.endIndex) >= 2 else {
        throw BridgeFrameError.invalidPacketBatch
      }
      let next = decodedPayload.index(after: cursor)
      let length = (Int(decodedPayload[cursor]) << 8) | Int(decodedPayload[next])
      guard length > 0 else { throw BridgeFrameError.invalidPacketBatch }
      let packetStart = decodedPayload.index(cursor, offsetBy: 2)
      guard
        let packetEnd = decodedPayload.index(
          packetStart,
          offsetBy: length,
          limitedBy: decodedPayload.endIndex
        )
      else {
        throw BridgeFrameError.invalidPacketBatch
      }
      let packet = Data(decodedPayload[packetStart..<packetEnd])
      _ = try Self.packet(packet)
      packets.append(packet)
      cursor = packetEnd
    }
    return packets
  }

  private static func packetBatchFrame(_ payload: Data) -> BridgeFrame {
    guard let compressed = compressPacketBatch(payload) else {
      return BridgeFrame(kind: .packetBatch, payload: payload)
    }
    return BridgeFrame(kind: .compressedPacketBatch, payload: compressed)
  }

  private static func compressPacketBatch(_ payload: Data) -> Data? {
    var compressed = Data(count: payload.count + 256)
    let compressedCount = compressed.withUnsafeMutableBytes { destination in
      payload.withUnsafeBytes { source in
        compression_encode_buffer(
          destination.bindMemory(to: UInt8.self).baseAddress!,
          destination.count,
          source.bindMemory(to: UInt8.self).baseAddress!,
          source.count,
          nil,
          COMPRESSION_LZFSE
        )
      }
    }
    guard compressedCount > 0, compressedCount + 4 < payload.count else { return nil }
    compressed.count = compressedCount
    var uncompressedLength = UInt32(payload.count).bigEndian
    var framed = Data()
    withUnsafeBytes(of: &uncompressedLength) { framed.append(contentsOf: $0) }
    framed.append(compressed)
    return framed
  }

  private static func decompressPacketBatch(_ payload: Data) throws -> Data {
    guard payload.count > 4 else { throw BridgeFrameError.invalidPacketBatch }
    let uncompressedLength = payload.prefix(4).reduce(UInt32(0)) {
      ($0 << 8) | UInt32($1)
    }
    guard uncompressedLength > 0, uncompressedLength <= maximumBatchPayloadLength else {
      throw BridgeFrameError.invalidPacketBatch
    }
    var decoded = Data(count: Int(uncompressedLength))
    let decodedCount = decoded.withUnsafeMutableBytes { destination in
      payload.dropFirst(4).withUnsafeBytes { source in
        compression_decode_buffer(
          destination.bindMemory(to: UInt8.self).baseAddress!,
          destination.count,
          source.bindMemory(to: UInt8.self).baseAddress!,
          source.count,
          nil,
          COMPRESSION_LZFSE
        )
      }
    }
    guard decodedCount == decoded.count else { throw BridgeFrameError.invalidPacketBatch }
    return decoded
  }

  public func encoded() -> Data {
    var encodedSequence = sequence.bigEndian
    var data = Data([Self.version, kind.rawValue])
    withUnsafeBytes(of: &encodedSequence) { data.append(contentsOf: $0) }
    var length = UInt32(payload.count).bigEndian
    withUnsafeBytes(of: &length) { data.append(contentsOf: $0) }
    data.append(payload)
    return data
  }

  public init(encoded data: Data) throws {
    guard data.count >= Self.headerLength else { throw BridgeFrameError.tooShort }
    guard data[0] == Self.version else {
      throw BridgeFrameError.unsupportedVersion(data[0])
    }
    guard let kind = BridgeFrameKind(rawValue: data[1]) else {
      throw BridgeFrameError.unknownKind(data[1])
    }
    let sequence = data[2..<4].reduce(UInt16(0)) { ($0 << 8) | UInt16($1) }
    let length = data[4..<8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    let actual = data.count - Self.headerLength
    guard Int(length) == actual else {
      throw BridgeFrameError.invalidLength(expected: Int(length), actual: actual)
    }
    self.kind = kind
    self.sequence = sequence
    self.payload = data.dropFirst(Self.headerLength)
  }
}
