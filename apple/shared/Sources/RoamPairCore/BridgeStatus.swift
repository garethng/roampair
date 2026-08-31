import Foundation

public struct BridgeStatus: Codable, Sendable, Equatable {
  public static let transportPort: UInt16 = 51_890

  public let state: String
  public let lastErrorCode: String
  public let generation: UInt64
  public let sessionLossCount: UInt64
  public let installCount: UInt64
  public let observedAt: String

  enum CodingKeys: String, CodingKey {
    case state
    case lastErrorCode = "last_error_code"
    case generation
    case sessionLossCount = "session_loss_count"
    case installCount = "install_count"
    case observedAt = "observed_at"
  }

  public init(
    state: String,
    lastErrorCode: String,
    generation: UInt64,
    sessionLossCount: UInt64,
    installCount: UInt64,
    observedAt: String
  ) {
    self.state = state
    self.lastErrorCode = lastErrorCode
    self.generation = generation
    self.sessionLossCount = sessionLossCount
    self.installCount = installCount
    self.observedAt = observedAt
  }

  public var requiresWiFiWarmup: Bool {
    state == "waiting_for_listener" && lastErrorCode == "remote_pairing_cold"
  }

  public var isReady: Bool {
    state == "active" || state == "installing"
  }

  public static func decodeIPv6UDPPacket(_ packet: Data) -> BridgeStatus? {
    decodeIPv6UDPJSON(packet, destinationPort: transportPort, as: BridgeStatus.self)
  }
}

func decodeIPv6UDPJSON<Value: Decodable>(
  _ packet: Data,
  destinationPort: UInt16,
  as _: Value.Type
) -> Value? {
  let ipv6HeaderLength = 40
  let udpHeaderLength = 8
  guard packet.count >= ipv6HeaderLength + udpHeaderLength,
    packet[0] >> 4 == 6,
    packet[6] == 17
  else { return nil }
  let packetDestinationPort = (UInt16(packet[42]) << 8) | UInt16(packet[43])
  guard packetDestinationPort == destinationPort else { return nil }
  let udpLength = Int((UInt16(packet[44]) << 8) | UInt16(packet[45]))
  guard udpLength >= udpHeaderLength, ipv6HeaderLength + udpLength <= packet.count else {
    return nil
  }
  let payload = packet.subdata(
    in: (ipv6HeaderLength + udpHeaderLength)..<(ipv6HeaderLength + udpLength)
  )
  return try? JSONDecoder().decode(Value.self, from: payload)
}
