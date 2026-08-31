import RoamPairCore
import RoamPairNetstack
import Foundation

final class UserspaceNetstack: NSObject, NetstackLoggerProtocol, NetstackPacketWriterProtocol,
  @unchecked Sendable
{
  typealias FrameHandler = @Sendable (BridgeFrame) -> Bool
  typealias EventHandler = @Sendable (String) -> Void

  private let frameHandler: FrameHandler
  private let eventHandler: EventHandler
  private let outputQueue = DispatchQueue(label: "roampair.ios.netstack.output")
  private var engine: NetstackEngine?
  private var pendingPackets: [Data] = []
  private var pendingBytes = 0
  private var flushScheduled = false

  init(
    remotePairingHost: String,
    remotePairingPort: UInt16,
    frameHandler: @escaping FrameHandler,
    eventHandler: @escaping EventHandler
  ) throws {
    self.frameHandler = frameHandler
    self.eventHandler = eventHandler
    super.init()

    var error: NSError?
    guard
      let engine = NetstackNewEngine(
        self,
        self,
        remotePairingHost,
        51_888,
        Int(remotePairingPort),
        &error
      )
    else {
      throw error ?? UserspaceNetstackError.initializationFailed
    }
    self.engine = engine
  }

  func stop() {
    engine?.close()
    engine = nil
    outputQueue.sync { flushPackets() }
  }

  func input(_ packet: Data) throws {
    guard let engine else { throw UserspaceNetstackError.inputFailed }
    try engine.inputPacket(packet)
  }

  @objc func writePacket(_ packet: Data?) {
    guard let packet else { return }
    outputQueue.async { [weak self] in self?.enqueue(packet) }
  }

  @objc func log(_ message: String?) {
    guard let message else { return }
    eventHandler(message)
  }

  private func enqueue(_ packet: Data) {
    let encodedLength = 2 + packet.count
    if pendingBytes + encodedLength > BridgeFrame.maximumBatchPayloadLength {
      flushPackets()
    }
    pendingPackets.append(packet)
    pendingBytes += encodedLength

    if isTCPControlPacket(packet) || pendingBytes >= 60 * 1024 {
      flushPackets()
      return
    }
    guard !flushScheduled else { return }
    flushScheduled = true
    outputQueue.asyncAfter(deadline: .now() + .milliseconds(1)) { [weak self] in
      guard let self else { return }
      flushScheduled = false
      flushPackets()
    }
  }

  private func flushPackets() {
    guard !pendingPackets.isEmpty else { return }
    let packets = pendingPackets
    pendingPackets.removeAll(keepingCapacity: true)
    pendingBytes = 0
    do {
      for frame in try BridgeFrame.packetBatches(packets) {
        guard frameHandler(frame) else {
          eventHandler("netstack output queue full")
          return
        }
      }
    } catch {
      eventHandler("netstack output failed: \(error)")
    }
  }

  private func isTCPControlPacket(_ packet: Data) -> Bool {
    guard packet.count >= 54, packet[6] == 6 else { return false }
    return packet[53] & 0x07 != 0
  }
}

private enum UserspaceNetstackError: Error {
  case initializationFailed
  case inputFailed
}
