import Darwin
import Foundation
import NetworkExtension
import RoamPairCore

final class PacketTunnelProvider: NEPacketTunnelProvider, @unchecked Sendable {
  private let diagnostics = ProviderDiagnostics()
  private let installStatus = ProviderInstallStatus()
  private let bridgeStatus = ProviderBridgeStatus()
  private var relay: RelayConnection?
  private var receiveTask: Task<Void, Never>?
  private var sendTask: Task<Void, Never>?
  private var statisticsTask: Task<Void, Never>?
  private var outboundContinuation: AsyncStream<BridgeFrame>.Continuation?

  private let outboundFrameCapacity = 64

  override func startTunnel(
    options: [String: NSObject]?,
    completionHandler: @escaping (Error?) -> Void
  ) {
    diagnostics.record("start requested")
    let completion = TunnelStartCompletion(completionHandler)
    guard
      let tunnelProtocol = protocolConfiguration as? NETunnelProviderProtocol,
      let rawConfiguration = tunnelProtocol.providerConfiguration as? [String: String],
      let rawURL = rawConfiguration["relayURL"],
      let relayURL = URL(string: rawURL),
      let token = rawConfiguration["token"],
      let deviceID = rawConfiguration["deviceID"],
      let remotePairingTargetHost = rawConfiguration["remotePairingTargetHost"],
      let remotePairingTargetPort = UInt16(
        rawConfiguration["remotePairingTargetPort"] ?? "49879"
      )
    else {
      diagnostics.record("start failed: invalid configuration")
      completion.call(ProviderError.invalidConfiguration)
      return
    }
    diagnostics.record(
      "configuration valid: device=\(deviceID) pairing=\(remotePairingTargetHost):\(remotePairingTargetPort)"
    )
    Task { [self] in
      do {
        do {
          try await applyNetworkSettings()
          diagnostics.record("network settings applied")
        } catch {
          throw startError(stage: "network settings", underlying: error)
        }
        let relay = RelayConnection(
          configuration: RelayConfiguration(
            url: relayURL,
            token: token,
            deviceID: deviceID,
            role: .ios
          ))
        self.relay = relay
        do {
          try await relay.connect()
          diagnostics.record("relay websocket connected")
          try await relay.send(ControlMessage(action: .peerReady).frame())
          diagnostics.record("relay peerReady sent")
        } catch {
          throw startError(stage: "relay", underlying: error)
        }
        startOutboundPump(using: relay)
        diagnostics.record("outbound pump started")
        diagnostics.record("kernel packet injection enabled")
        receiveTask = Task { await receiveFrames(from: relay) }
        readPackets(using: relay)
        diagnostics.record("tunnel ready")
        completion.call(nil)
      } catch {
        diagnostics.record("start failed: \(error.localizedDescription)")
        completion.call(error)
      }
    }
  }

  override func stopTunnel(
    with reason: NEProviderStopReason,
    completionHandler: @escaping () -> Void
  ) {
    diagnostics.record("stop requested: reason=\(reason.rawValue)")
    receiveTask?.cancel()
    receiveTask = nil
    sendTask?.cancel()
    sendTask = nil
    statisticsTask?.cancel()
    statisticsTask = nil
    outboundContinuation?.finish()
    outboundContinuation = nil
    if let relay {
      Task { await relay.disconnect() }
    }
    self.relay = nil
    completionHandler()
  }

  override func handleAppMessage(
    _ messageData: Data,
    completionHandler: ((Data?) -> Void)? = nil
  ) {
    switch String(decoding: messageData, as: UTF8.self) {
    case "install-status":
      completionHandler?(installStatus.snapshot())
    case "bridge-status":
      completionHandler?(bridgeStatus.snapshot())
    default:
      completionHandler?(diagnostics.snapshot())
    }
  }

  private func applyNetworkSettings() async throws {
    let settings = NEPacketTunnelNetworkSettings(tunnelRemoteAddress: "127.0.0.1")
    let ipv6 = NEIPv6Settings(
      addresses: ["fd42:6462:7269::2"],
      networkPrefixLengths: [64]
    )
    ipv6.includedRoutes = [
      NEIPv6Route(
        destinationAddress: "fd42:6462:7269::",
        networkPrefixLength: 64
      )
    ]
    settings.ipv6Settings = ipv6
    settings.mtu = 1500

    try await setTunnelNetworkSettings(settings)
  }

  private func readPackets(using relay: RelayConnection) {
    packetFlow.readPackets { [weak self] packets, _ in
      guard let self else { return }
      do {
        for frame in try BridgeFrame.packetBatches(packets) {
          guard let continuation = self.outboundContinuation else { return }
          switch continuation.yield(frame) {
          case .enqueued:
            continue
          case .dropped:
            self.cancelTunnelWithError(ProviderError.outboundQueueFull)
            return
          case .terminated:
            return
          @unknown default:
            self.cancelTunnelWithError(ProviderError.outboundQueueFull)
            return
          }
        }
        for packet in packets {
          if let summary = self.trackedTCPSummary(packet, direction: "outbound") {
            self.sendDiagnostic(summary)
          }
        }
        self.readPackets(using: relay)
      } catch {
        self.cancelTunnelWithError(error)
      }
    }
  }

  private func startOutboundPump(using relay: RelayConnection) {
    let (frames, continuation) = AsyncStream<BridgeFrame>.makeStream(
      bufferingPolicy: .bufferingOldest(outboundFrameCapacity)
    )
    outboundContinuation = continuation
    sendTask = Task { [weak self] in
      do {
        for await frame in frames {
          try Task.checkCancellation()
          try await relay.send(frame)
        }
      } catch {
        if !Task.isCancelled {
          self?.diagnostics.record("outbound pump failed: \(error.localizedDescription)")
          self?.cancelTunnelWithError(error)
        }
      }
    }
    statisticsTask = Task { [weak self] in
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(5))
        guard !Task.isCancelled, let self else { return }
        let statistics = await relay.statistics()
        self.diagnostics.record("relay stats: \(statistics.summary)")
        let frame = BridgeFrame(
          kind: .diagnostic,
          payload: Data("iOS relay stats: \(statistics.summary)".utf8)
        )
        switch continuation.yield(frame) {
        case .dropped:
          self.cancelTunnelWithError(ProviderError.outboundQueueFull)
          return
        case .terminated:
          return
        case .enqueued:
          continue
        @unknown default:
          return
        }
      }
    }
  }

  private func sendDiagnostic(_ message: String) {
    diagnostics.record(message)
    guard let outboundContinuation else { return }
    let frame = BridgeFrame(kind: .diagnostic, payload: Data(message.utf8))
    if case .dropped = outboundContinuation.yield(frame) {
      cancelTunnelWithError(ProviderError.outboundQueueFull)
    }
  }

  private func receiveFrames(from relay: RelayConnection) async {
    do {
      while !Task.isCancelled {
        let frame = try await relay.receive()
        switch frame.kind {
        case .ipv4:
          let accepted = packetFlow.writePackets(
            [frame.payload],
            withProtocols: [NSNumber(value: AF_INET)]
          )
          reportTrackedTCP(frame.payload, accepted: accepted)
        case .ipv6:
          try receiveIPv6Packet(frame.payload)
        case .packetBatch, .compressedPacketBatch:
          try receivePacketBatch(frame.decodedPackets())
        case .control, .diagnostic, .flowAcknowledgement:
          break
        }
      }

    } catch {
      if !Task.isCancelled {
        diagnostics.record("receive pump failed: \(error.localizedDescription)")
        cancelTunnelWithError(error)
      }
    }
  }

  private func receiveIPv6Packet(_ packet: Data) throws {
    if consumeStatusPacket(packet) { return }
    let accepted = packetFlow.writePackets(
      [packet],
      withProtocols: [NSNumber(value: AF_INET6)]
    )
    reportTrackedTCP(packet, accepted: accepted)
  }

  private func receivePacketBatch(_ packets: [Data]) throws {
    var forwardedPackets: [Data] = []
    var protocols: [NSNumber] = []
    forwardedPackets.reserveCapacity(packets.count)
    protocols.reserveCapacity(packets.count)

    for packet in packets {
      guard let version = packet.first.map({ $0 >> 4 }) else {
        throw BridgeFrameError.invalidPacketBatch
      }
      switch version {
      case 6:
        if consumeStatusPacket(packet) { continue }
        forwardedPackets.append(packet)
        protocols.append(NSNumber(value: AF_INET6))
      case 4:
        forwardedPackets.append(packet)
        protocols.append(NSNumber(value: AF_INET))
      default:
        throw BridgeFrameError.invalidPacketBatch
      }
    }

    guard !forwardedPackets.isEmpty else { return }
    let accepted = packetFlow.writePackets(forwardedPackets, withProtocols: protocols)
    if !accepted {
      diagnostics.record("packet batch rejected: count=\(forwardedPackets.count)")
    }
    for packet in forwardedPackets {
      reportTrackedTCP(packet, accepted: accepted)
    }
  }

  private func consumeStatusPacket(_ packet: Data) -> Bool {
    if let status = BridgeStatus.decodeIPv6UDPPacket(packet) {
      if bridgeStatus.update(status) {
        diagnostics.record(
          "bridge status: \(status.state) error=\(status.lastErrorCode) generation=\(status.generation)"
        )
      }
      return true
    }
    if let status = InstallStatus.decodeIPv6UDPPacket(packet) {
      installStatus.update(status)
      diagnostics.record("install status: \(status.stage.rawValue) \(status.percent)%")
      return true
    }
    return false
  }

  private func reportTrackedTCP(_ packet: Data, accepted: Bool) {
    guard let summary = trackedTCPSummary(packet, direction: "inbound") else { return }
    sendDiagnostic("\(summary) packetFlowAccepted=\(accepted)")
  }

  private func trackedTCPSummary(_ packet: Data, direction: String) -> String? {
    guard packet.count >= 60, packet[0] >> 4 == 6, packet[6] == UInt8(IPPROTO_TCP) else {
      return nil
    }
    let sourcePort = (UInt16(packet[40]) << 8) | UInt16(packet[41])
    let destinationPort = (UInt16(packet[42]) << 8) | UInt16(packet[43])
    guard [49_879, 49_880].contains(sourcePort) || [49_879, 49_880].contains(destinationPort)
    else {
      return nil
    }
    return "tcp \(direction) src=\(sourcePort) dst=\(destinationPort) "
      + "flags=0x\(String(packet[53], radix: 16)) bytes=\(packet.count)"
  }

  private func startError(stage: String, underlying: Error) -> NSError {
    NSError(
      domain: "dev.roampair.tunnel",
      code: 1,
      userInfo: [
        NSLocalizedDescriptionKey: "\(stage): \(underlying.localizedDescription)"
      ]
    )
  }

}

private final class ProviderDiagnostics: @unchecked Sendable {
  private let lock = NSLock()
  private var entries: [String] = []
  private let maximumEntries = 80

  func record(_ message: String) {
    let timestamp = Date.now.formatted(
      .dateTime.hour().minute().second().secondFraction(.fractional(3))
    )
    lock.lock()
    entries.append("\(timestamp) \(message)")
    if entries.count > maximumEntries {
      entries.removeFirst(entries.count - maximumEntries)
    }
    lock.unlock()
  }

  func snapshot() -> Data {
    lock.lock()
    let text = entries.joined(separator: "\n")
    lock.unlock()
    return Data(text.utf8)
  }
}

private final class ProviderInstallStatus: @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?

  func update(_ status: InstallStatus) {
    guard let encoded = try? JSONEncoder().encode(status) else { return }
    lock.lock()
    data = encoded
    lock.unlock()
  }

  func snapshot() -> Data? {
    lock.lock()
    let snapshot = data
    lock.unlock()
    return snapshot
  }
}

private final class ProviderBridgeStatus: @unchecked Sendable {
  private let lock = NSLock()
  private var data: Data?
  private var status: BridgeStatus?

  @discardableResult
  func update(_ newStatus: BridgeStatus) -> Bool {
    guard let encoded = try? JSONEncoder().encode(newStatus) else { return false }
    lock.lock()
    let changed =
      status.map {
        $0.state != newStatus.state || $0.lastErrorCode != newStatus.lastErrorCode
          || $0.generation != newStatus.generation
          || $0.sessionLossCount != newStatus.sessionLossCount
          || $0.installCount != newStatus.installCount
      } ?? true
    status = newStatus
    data = encoded
    lock.unlock()
    return changed
  }

  func snapshot() -> Data? {
    lock.lock()
    let snapshot = data
    lock.unlock()
    return snapshot
  }
}

private final class TunnelStartCompletion: @unchecked Sendable {
  private let handler: (Error?) -> Void

  init(_ handler: @escaping (Error?) -> Void) {
    self.handler = handler
  }

  func call(_ error: Error?) {
    handler(error)
  }
}

private enum ProviderError: LocalizedError {
  case invalidConfiguration
  case outboundQueueFull

  var errorDescription: String? {
    switch self {
    case .invalidConfiguration: "Relay configuration is incomplete"
    case .outboundQueueFull: "Relay outbound queue is full"
    }
  }
}
