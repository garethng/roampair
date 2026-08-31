import Foundation
import Testing

@testable import RoamPairCore

@Test func frameRoundTrip() throws {
  let packet = Data([0x60, 0, 0, 0])
  let frame = try BridgeFrame.packet(packet).withSequence(0x1234)
  #expect(frame.kind == .ipv6)
  #expect(frame.sequence == 0x1234)
  #expect(try BridgeFrame(encoded: frame.encoded()) == frame)
}

@Test func rejectsTruncatedPayload() throws {
  let bytes = Data([1, BridgeFrameKind.ipv4.rawValue, 0, 0, 0, 0, 0, 2, 0x45])
  #expect(throws: BridgeFrameError.invalidLength(expected: 2, actual: 1)) {
    try BridgeFrame(encoded: bytes)
  }
}

@Test func controlRoundTrip() throws {
  let source = ControlMessage(
    action: .peerReady,
    generation: UUID(uuidString: "EA5C80D7-6674-45C2-A65D-DBF2D571BC0E")!
  )
  #expect(try ControlMessage.decode(source.frame()) == source)
}

@Test func installStatusDecodesDaemonPayload() throws {
  let payload = Data(
    #"{"stage":"uploading","percent":42,"status":"Uploading","display_name":"Alarm One","package_name":"alarm.app","bundle_identifier":"com.echopie.alarm","short_version":"2.4.0","build_version":"301","updated_at":"2026-08-31T12:00:00Z"}"#
      .utf8
  )
  let status = try JSONDecoder().decode(InstallStatus.self, from: payload)
  #expect(status.stage == .uploading)
  #expect(status.displayName == "Alarm One")
  #expect(status.shortVersion == "2.4.0")
  #expect(status.buildVersion == "301")
  #expect(status.percent == 42)
}

@Test func installStatusDecodesIPv6UDPTransport() throws {
  let payload = Data(
    #"{"stage":"installing","percent":60,"status":"InstallingApplication","display_name":"Alarm One","package_name":"alarm.app","bundle_identifier":"com.echopie.alarm","short_version":"2.4.0","build_version":"301","updated_at":"2026-08-31T12:00:00Z"}"#
      .utf8
  )
  let udpLength = payload.count + 8
  var packet = Data(repeating: 0, count: 48)
  packet[0] = 0x60
  packet[6] = 17
  packet[42] = UInt8(InstallStatus.transportPort >> 8)
  packet[43] = UInt8(InstallStatus.transportPort & 0xff)
  packet[44] = UInt8(udpLength >> 8)
  packet[45] = UInt8(udpLength & 0xff)
  packet.append(payload)

  let status = InstallStatus.decodeIPv6UDPPacket(packet)
  #expect(status?.stage == .installing)
  #expect(status?.percent == 60)
  #expect(status?.displayName == "Alarm One")
}

@Test func bridgeStatusDecodesIPv6UDPTransportAndRequiresWiFiOnlyWhenCold() throws {
  let coldPayload = Data(
    #"{"state":"waiting_for_listener","last_error_code":"remote_pairing_cold","generation":2,"session_loss_count":1,"install_count":3,"observed_at":"2026-08-31T12:00:00Z"}"#
      .utf8
  )
  let coldStatus = BridgeStatus.decodeIPv6UDPPacket(
    ipv6UDPPacket(payload: coldPayload, destinationPort: BridgeStatus.transportPort)
  )
  #expect(coldStatus?.state == "waiting_for_listener")
  #expect(coldStatus?.requiresWiFiWarmup == true)
  #expect(coldStatus?.isReady == false)

  let activePayload = Data(
    #"{"state":"active","last_error_code":"","generation":3,"session_loss_count":1,"install_count":3,"observed_at":"2026-08-31T12:00:02Z"}"#
      .utf8
  )
  let activeStatus = BridgeStatus.decodeIPv6UDPPacket(
    ipv6UDPPacket(payload: activePayload, destinationPort: BridgeStatus.transportPort)
  )
  #expect(activeStatus?.requiresWiFiWarmup == false)
  #expect(activeStatus?.isReady == true)
}

@Test func packetBatchRoundTripAndSplit() throws {
  let first = Data([0x60, 0, 0, 0])
  let second = Data([0x45, 0, 0, 0])
  let frames = try BridgeFrame.packetBatches(
    [first, second],
    maximumPayloadLength: 7
  )
  #expect(frames.count == 2)
  #expect(try frames.flatMap { try $0.decodedPackets() } == [first, second])
  #expect(try frames.map { try BridgeFrame(encoded: $0.encoded()) } == frames)
}

@Test func compressiblePacketBatchRoundTrip() throws {
  var packet = Data(repeating: 0, count: 1_500)
  packet[0] = 0x60
  let frames = try BridgeFrame.packetBatches(Array(repeating: packet, count: 20))

  #expect(frames.count == 1)
  #expect(frames[0].kind == .compressedPacketBatch)
  #expect(try frames[0].decodedPackets() == Array(repeating: packet, count: 20))
}

@Test func flowAcknowledgementRoundTrip() throws {
  let frame = BridgeFrame.flowAcknowledgement(for: 0xCAFE).withSequence(7)
  let decoded = try BridgeFrame(encoded: frame.encoded())

  #expect(decoded.kind == .flowAcknowledgement)
  #expect(decoded.sequence == 7)
  #expect(decoded.acknowledgedSequence == 0xCAFE)
}

@Test func joinConfigurationRoundTrip() throws {
  let configuration = try JoinConfiguration(
    relayURL: "wss://relay.example.com/v1/relay",
    token: "long-lived-token",
    deviceID: "primary-iphone"
  )

  let joinURL = try configuration.joinURL()
  #expect(try JoinConfiguration(joinURL: joinURL) == configuration)
  #expect(joinURL.absoluteString.hasPrefix("roampair://join/"))
}

@Test func joinConfigurationRejectsOtherSchemes() {
  #expect(throws: JoinConfigurationError.invalidRelayURL) {
    try JoinConfiguration(
      relayURL: "https://relay.example.com/v1/relay",
      token: "token",
      deviceID: "primary-iphone"
    )
  }
}

@Test func rejectsMalformedPacketBatch() throws {
  let frame = BridgeFrame(kind: .packetBatch, payload: Data([0, 4, 0x60]))
  #expect(throws: BridgeFrameError.invalidPacketBatch) {
    try frame.decodedPackets()
  }
}

private func ipv6UDPPacket(payload: Data, destinationPort: UInt16) -> Data {
  let udpLength = payload.count + 8
  var packet = Data(repeating: 0, count: 48)
  packet[0] = 0x60
  packet[6] = 17
  packet[42] = UInt8(destinationPort >> 8)
  packet[43] = UInt8(destinationPort & 0xff)
  packet[44] = UInt8(udpLength >> 8)
  packet[45] = UInt8(udpLength & 0xff)
  packet.append(payload)
  return packet
}
