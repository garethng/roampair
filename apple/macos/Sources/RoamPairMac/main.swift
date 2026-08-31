import Darwin
import Foundation
import RoamPairCore
import UTunShim

enum CLIError: Error, CustomStringConvertible {
  case configuration(String)
  case system(String)

  var description: String {
    switch self {
    case .configuration(let value), .system(let value): return value
    }
  }
}

private final class UTun: @unchecked Sendable {
  let fileDescriptor: Int32
  let name: String

  init() throws {
    var nameBuffer = [CChar](repeating: 0, count: Int(IFNAMSIZ))
    let fd = db_utun_open(&nameBuffer, nameBuffer.count)
    guard fd >= 0 else {
      throw CLIError.system("utun open failed: \(String(cString: strerror(errno)))")
    }
    fileDescriptor = fd
    let end = nameBuffer.firstIndex(of: 0) ?? nameBuffer.endIndex
    name = String(decoding: nameBuffer[..<end].map(UInt8.init(bitPattern:)), as: UTF8.self)
  }

  deinit { close(fileDescriptor) }

  func readPacket() throws -> Data {
    var buffer = [UInt8](repeating: 0, count: 65_536)
    let count = db_utun_read(fileDescriptor, &buffer, buffer.count)
    guard count > 0 else {
      throw CLIError.system("utun read failed: \(String(cString: strerror(errno)))")
    }
    return Data(buffer.prefix(Int(count)))
  }

  func writePacket(_ packet: Data) throws {
    let count = packet.withUnsafeBytes {
      db_utun_write(fileDescriptor, $0.baseAddress, packet.count)
    }
    guard count == packet.count else {
      throw CLIError.system("utun write failed: \(String(cString: strerror(errno)))")
    }
  }

  func readPacketBatch(maxPacketCount: Int = 64) throws -> [Data] {
    var packets = [try readPacket()]
    while packets.count < maxPacketCount {
      var descriptor = pollfd(
        fd: fileDescriptor,
        events: Int16(POLLIN),
        revents: 0
      )
      let timeout: Int32 = packets.count == 1 ? 2 : 0
      let ready = Darwin.poll(&descriptor, 1, timeout)
      if ready == 0 { break }
      if ready < 0 {
        if errno == EINTR { continue }
        throw CLIError.system("utun poll failed: \(String(cString: strerror(errno)))")
      }
      guard descriptor.revents & Int16(POLLIN) != 0 else { break }
      packets.append(try readPacket())
    }
    return packets
  }
}

private func run(_ executable: String, _ arguments: [String]) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw CLIError.system("\(executable) failed with status \(process.terminationStatus)")
  }
}

private func configure(_ tunnel: UTun) throws {
  try run(
    "/sbin/ifconfig",
    [
      tunnel.name, "inet6", "fd42:6462:7269::1", "prefixlen", "64", "up",
    ])
}

private func handleConfigurationCommand(_ arguments: [String]) throws -> Bool {
  guard let command = arguments.first else { return false }
  switch command {
  case "setup":
    guard arguments.count == 2 || arguments.count == 3 else {
      throw CLIError.configuration("usage: roampair-mac setup <wss-relay-url> [device-id]")
    }
    let existingToken = ConfigurationStore.exists ? try ConfigurationStore.load().token : nil
    let token = try existingToken ?? BootstrapCode.generateToken()
    let configuration = try JoinConfiguration(
      relayURL: arguments[1],
      token: token,
      deviceID: arguments.count == 3 ? arguments[2] : "primary-iphone"
    )
    try ConfigurationStore.save(configuration)
    print("configuration saved: \(ConfigurationStore.fileURL.path)")
    print("relay token: \(token)")
    print("set this value as ROAMPAIR_TOKEN on the relay, then start roampair-mac")
    return true
  case "token":
    guard arguments.count == 1 else {
      throw CLIError.configuration("usage: roampair-mac token")
    }
    print(try ConfigurationStore.load().token)
    return true
  case "rotate-token":
    guard arguments.count == 1 else {
      throw CLIError.configuration("usage: roampair-mac rotate-token")
    }
    let existing = try ConfigurationStore.load()
    let configuration = try JoinConfiguration(
      relayURL: existing.relayURL,
      token: BootstrapCode.generateToken(),
      deviceID: existing.deviceID
    )
    try ConfigurationStore.save(configuration)
    print(configuration.token)
    print("update ROAMPAIR_TOKEN on the relay before restarting the bridge")
    return true
  case "help", "--help", "-h":
    print(
      """
      usage:
        roampair-mac setup <wss-relay-url> [device-id]
        roampair-mac token
        roampair-mac rotate-token
        roampair-mac
      """)
    return true
  default:
    throw CLIError.configuration("unknown command: \(command); run roampair-mac --help")
  }
}

@main
struct RoamPairMac {
  static func main() async {
    setbuf(stdout, nil)
    setbuf(stderr, nil)
    do {
      let arguments = Array(CommandLine.arguments.dropFirst())
      if try handleConfigurationCommand(arguments) {
        return
      }
      let joinConfiguration = try ConfigurationStore.load()
      guard let relayURL = URL(string: joinConfiguration.relayURL) else {
        throw CLIError.configuration("stored relay URL is invalid")
      }
      print("Scan this QR code in RoamPair to connect:")
      print(try BootstrapCode.terminalQRCode(for: joinConfiguration.joinURL().absoluteString))
      print("relay: \(joinConfiguration.relayURL)")
      print("device: \(joinConfiguration.deviceID)")
      print("waiting for iPhone relay connection")

      let tunnel: UTun?
      if getuid() == 0 {
        let configuredTunnel = try UTun()
        try configure(configuredTunnel)
        tunnel = configuredTunnel
        print("tunnel ready: interface=\(configuredTunnel.name) address=fd42:6462:7269::1/64")
      } else {
        tunnel = nil
        print("tunnel disabled: run as root to expose the RoamPair IPv6")
      }

      let relay = RelayConnection(
        configuration: RelayConfiguration(
          url: relayURL,
          token: joinConfiguration.token,
          deviceID: joinConfiguration.deviceID,
          role: .mac
        ),
        maximumInFlightDataBytes: 2 * 1024 * 1024
      )
      try await relay.connect()
      try await relay.send(ControlMessage(action: .peerReady).frame())
      print("relay connected: device=\(joinConfiguration.deviceID)")

      try await withThrowingTaskGroup(of: Void.self) { group in
        if let tunnel {
          group.addTask {
            while !Task.isCancelled {
              let packets = try await Task.detached { try tunnel.readPacketBatch() }.value
              for frame in try BridgeFrame.packetBatches(packets) {
                try await relay.send(frame)
              }
            }
          }
        }
        group.addTask {
          while !Task.isCancelled {
            let frame = try await relay.receive()
            switch frame.kind {
            case .ipv4, .ipv6:
              try tunnel?.writePacket(frame.payload)
            case .packetBatch, .compressedPacketBatch:
              if let tunnel {
                for packet in try frame.decodedPackets() {
                  try tunnel.writePacket(packet)
                }
              }
            case .control, .flowAcknowledgement:
              continue
            case .diagnostic:
              print("peer diagnostic: \(String(decoding: frame.payload, as: UTF8.self))")
            }
          }
        }
        group.addTask {
          while !Task.isCancelled {
            try await Task.sleep(for: .seconds(5))
            let statistics = await relay.statistics()
            print("relay stats: \(statistics.summary)")
          }
        }
        try await group.next()
        group.cancelAll()
      }
    } catch {
      fputs("roampair-mac: \(error)\n", stderr)
      exit(1)
    }
  }
}
