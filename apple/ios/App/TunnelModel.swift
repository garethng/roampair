import Foundation
import Network
import NetworkExtension
import RoamPairCore

struct ConnectionNextStep {
  enum Tone {
    case normal
    case attention
    case success
  }

  let title: String
  let detail: String
  let symbol: String
  let tone: Tone
}

@MainActor
final class TunnelModel: ObservableObject {
  @Published var relayURL = ""
  @Published var token = ""
  @Published var deviceID = "primary-iphone"
  @Published var status = "Not configured"
  @Published var remotePairingPort = "Searching"
  @Published var diagnostics = "Waiting for provider diagnostics"
  @Published var installStatus: InstallStatus?
  @Published var bridgeStatus: BridgeStatus?
  @Published var isUsingWiFi = false
  @Published var hasFreshRemotePairingListener = false
  @Published var bridgeStatusIsStale = true
  @Published var isBusy = false

  private let defaults = UserDefaults.standard
  private var manager: NETunnelProviderManager?
  private var browser: NWBrowser?
  private var resolutionConnections: [NWConnection] = []
  private var remotePairingHost = ""
  private let pathMonitor = NWPathMonitor()
  private var bridgeStatusReceivedAt: Date?

  init() {
    let bundledRelay =
      Bundle.main.object(forInfoDictionaryKey: "RoamPairDefaultRelayURL") as? String
    let bundledToken =
      Bundle.main.object(forInfoDictionaryKey: "RoamPairDefaultToken") as? String
    let bundledDeviceID =
      Bundle.main.object(forInfoDictionaryKey: "RoamPairDefaultDeviceID") as? String
    relayURL = defaults.string(forKey: "relayURL") ?? bundledRelay ?? ""
    token = defaults.string(forKey: "token") ?? bundledToken ?? ""
    deviceID = defaults.string(forKey: "deviceID") ?? bundledDeviceID ?? "primary-iphone"
    let cachedHost = defaults.string(forKey: "remotePairingHost") ?? ""
    if Self.isUsableRemotePairingHost(cachedHost) {
      remotePairingHost = cachedHost
      remotePairingPort = defaults.string(forKey: "remotePairingPort") ?? "Searching"
    }
    Task { await loadManager() }
    Task { [weak self] in
      while !Task.isCancelled {
        self?.refreshConnectionStatus()
        self?.refreshDiagnostics()
        self?.refreshInstallStatus()
        self?.refreshBridgeStatus()
        self?.refreshBridgeStatusStaleness()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    startNetworkMonitoring()
    startRemotePairingDiscovery()
  }

  var needsWiFiAction: Bool {
    !bridgeStatusIsStale && bridgeStatus?.requiresWiFiWarmup == true && !isUsingWiFi
  }

  var isWarmingOnWiFi: Bool {
    !bridgeStatusIsStale && bridgeStatus?.requiresWiFiWarmup == true && isUsingWiFi
  }

  var isConfigured: Bool {
    URL(string: relayURL) != nil && !token.isEmpty && !deviceID.isEmpty
  }

  var connectionProgress: Double {
    guard status == "Connected" else {
      return status == "Connecting" || status == "Reconnecting" ? 0.2 : 0
    }
    guard !bridgeStatusIsStale, let bridgeStatus else { return 0.4 }
    switch bridgeStatus.state {
    case "waiting_for_listener": return 0.55
    case "connecting": return 0.75
    case "recovering": return 0.85
    case "active", "installing": return 1
    default: return 0.45
    }
  }

  var connectionHeadline: String {
    guard status == "Connected" else {
      return status == "Connecting" || status == "Reconnecting"
        ? "Connecting VPN" : "VPN disconnected"
    }
    guard !bridgeStatusIsStale, let bridgeStatus else { return "Waiting for Mac" }
    switch bridgeStatus.state {
    case "waiting_for_listener":
      return bridgeStatus.requiresWiFiWarmup
        ? (isUsingWiFi ? "Warming RemotePairing" : "Wi-Fi required")
        : "Waiting for RemotePairing"
    case "connecting": return "Authenticating RemotePairing"
    case "active": return "Ready to install"
    case "installing": return "Installing app"
    case "recovering": return "Recovering installation service"
    case "session_lost": return "RemotePairing session lost"
    case "stopping": return "Stopping"
    default: return bridgeStatus.state.replacingOccurrences(of: "_", with: " ").capitalized
    }
  }

  var connectionDetail: String {
    if needsWiFiAction {
      return "Connect this iPhone to any Wi-Fi. The Mac does not need to use the same network."
    }
    if isWarmingOnWiFi {
      return "Keep this iPhone unlocked and RoamPair connected until the session becomes active."
    }
    guard status == "Connected" else { return "Start the RoamPair VPN to reach the Mac bridge." }
    guard !bridgeStatusIsStale, let bridgeStatus else {
      return "The VPN is connected. Waiting for a status heartbeat from the Mac."
    }
    switch bridgeStatus.state {
    case "active":
      return "The warm RemotePairing session can continue when this iPhone switches to cellular."
    case "installing": return "Keep RoamPair connected until installation and verification finish."
    case "connecting": return "The Mac is opening the authenticated Apple device session."
    case "recovering":
      return "The Mac is retaining the warm tunnel while an Apple service recovers."
    default:
      return bridgeStatus.lastErrorCode.isEmpty
        ? "Waiting for the next bridge transition."
        : "Bridge error: \(bridgeStatus.lastErrorCode)"
    }
  }

  var bridgeStateLabel: String {
    guard !bridgeStatusIsStale, let bridgeStatus else { return "No heartbeat" }
    return bridgeStatus.state.replacingOccurrences(of: "_", with: " ").capitalized
  }

  var remotePairingSourceLabel: String {
    if hasFreshRemotePairingListener { return "Discovered now" }
    return UInt16(remotePairingPort) == nil ? "Not found" : "Cached"
  }

  var nextStep: ConnectionNextStep {
    guard status == "Connected" else {
      if status == "Connecting" || status == "Reconnecting" {
        return ConnectionNextStep(
          title: "Wait for VPN",
          detail: "Keep RoamPair open while the encrypted relay connection starts.",
          symbol: "hourglass",
          tone: .normal
        )
      }
      if !isConfigured {
        return ConnectionNextStep(
          title: "Scan the Mac QR code",
          detail: "Start the Mac CLI, then scan its connection code here.",
          symbol: "qrcode.viewfinder",
          tone: .attention
        )
      }
      return ConnectionNextStep(
        title: "Connect RoamPair",
        detail: "Confirm the relay settings below, then tap Save and connect.",
        symbol: "play.circle",
        tone: .attention
      )
    }

    guard !bridgeStatusIsStale, let bridgeStatus else {
      return ConnectionNextStep(
        title: "Start the Mac CLI",
        detail: "Keep this VPN connected, then start the RoamPair agent on the Mac.",
        symbol: "desktopcomputer",
        tone: .attention
      )
    }

    switch bridgeStatus.state {
    case "waiting_for_listener" where bridgeStatus.requiresWiFiWarmup && !isUsingWiFi:
      return ConnectionNextStep(
        title: "Connect this iPhone to Wi-Fi",
        detail: "Any Wi-Fi works. The Mac does not need to be on the same network.",
        symbol: "wifi",
        tone: .attention
      )
    case "waiting_for_listener" where bridgeStatus.requiresWiFiWarmup:
      return ConnectionNextStep(
        title: "Keep the iPhone unlocked",
        detail: "Wi-Fi is connected. Keep RoamPair open until the Mac bridge becomes active.",
        symbol: "lock.open",
        tone: .normal
      )
    case "waiting_for_listener":
      return ConnectionNextStep(
        title: "Wait for RemotePairing",
        detail: "Keep the iPhone unlocked while the Mac reacquires the listener.",
        symbol: "antenna.radiowaves.left.and.right",
        tone: .normal
      )
    case "connecting":
      return ConnectionNextStep(
        title: "Keep the iPhone unlocked",
        detail: "The Mac is authenticating the paired device session.",
        symbol: "lock.open",
        tone: .normal
      )
    case "active":
      if installStatus?.stage == .completed {
        return ConnectionNextStep(
          title: "Open the installed app",
          detail: "The last installation completed successfully. Wi-Fi is no longer required.",
          symbol: "checkmark.circle.fill",
          tone: .success
        )
      }
      return ConnectionNextStep(
        title: "Start installation on the Mac",
        detail: "The bridge is ready. Wi-Fi is no longer required.",
        symbol: "shippingbox",
        tone: .success
      )
    case "installing":
      return ConnectionNextStep(
        title: "Wait for installation",
        detail: "Keep RoamPair connected until upload, installation, and verification finish.",
        symbol: "arrow.down.app",
        tone: .normal
      )
    case "recovering":
      return ConnectionNextStep(
        title: "Wait for service recovery",
        detail: "Keep RoamPair connected while the Mac restores the installation service.",
        symbol: "arrow.clockwise",
        tone: .attention
      )
    case "session_lost":
      return ConnectionNextStep(
        title: isUsingWiFi ? "Keep the iPhone unlocked" : "Connect this iPhone to Wi-Fi",
        detail: "The paired session was lost and must be reacquired before another install.",
        symbol: isUsingWiFi ? "lock.open" : "wifi",
        tone: .attention
      )
    case "stopping":
      return ConnectionNextStep(
        title: "Wait for the Mac CLI to stop",
        detail: "Reconnect after the Mac agent has finished stopping.",
        symbol: "stop.circle",
        tone: .normal
      )
    default:
      return ConnectionNextStep(
        title: "Check provider diagnostics",
        detail: "The bridge reported an unknown state: \(bridgeStatus.state).",
        symbol: "exclamationmark.triangle",
        tone: .attention
      )
    }
  }

  func saveAndConnect() async {
    guard URL(string: relayURL) != nil, !token.isEmpty, !deviceID.isEmpty else {
      status = "Relay URL, token, and device ID are required"
      return
    }
    isBusy = true
    defer { isBusy = false }
    do {
      let manager = manager ?? NETunnelProviderManager()
      let tunnelProtocol = NETunnelProviderProtocol()
      guard let appBundleIdentifier = Bundle.main.bundleIdentifier else {
        status = "The app bundle identifier is unavailable"
        return
      }
      tunnelProtocol.providerBundleIdentifier = "\(appBundleIdentifier).tunnel"
      tunnelProtocol.serverAddress = relayURL
      tunnelProtocol.providerConfiguration = configurationDictionary()
      manager.protocolConfiguration = tunnelProtocol
      manager.localizedDescription = "RoamPair"
      manager.isEnabled = true
      try await manager.saveToPreferences()
      try await manager.loadFromPreferences()
      self.manager = manager
      persistFields()
      try manager.connection.startVPNTunnel()
      status = "Connecting"
      for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(500))
        status = statusText(manager.connection.status)
        if manager.connection.status == .disconnected {
          status = await disconnectStatus(for: manager.connection)
          break
        }
        if manager.connection.status == .connected {
          break
        }
      }
    } catch {
      status = "Connect failed: \(error.localizedDescription)"
    }
  }

  func importAndConnect(_ scannedValue: String) async {
    do {
      guard let url = URL(string: scannedValue) else {
        throw JoinConfigurationError.invalidURL
      }
      let configuration = try JoinConfiguration(joinURL: url)
      if let manager, manager.connection.status != .disconnected {
        manager.connection.stopVPNTunnel()
        for _ in 0..<20 {
          if manager.connection.status == .disconnected { break }
          try await Task.sleep(for: .milliseconds(250))
        }
      }
      relayURL = configuration.relayURL
      token = configuration.token
      deviceID = configuration.deviceID
      persistFields()
      await saveAndConnect()
    } catch JoinConfigurationError.unsupportedVersion(let version) {
      status = "QR code version \(version) is not supported"
    } catch {
      status = "Invalid RoamPair QR code"
    }
  }

  func disconnect() {
    manager?.connection.stopVPNTunnel()
    status = "Disconnected"
  }

  func refreshDiagnostics() {
    guard let session = manager?.connection as? NETunnelProviderSession else {
      diagnostics = "Provider session unavailable"
      return
    }
    do {
      try session.sendProviderMessage(Data("diagnostics".utf8)) { [weak self] data in
        Task { @MainActor [weak self] in
          guard let data, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            self?.diagnostics = "Provider returned no diagnostics"
            return
          }
          self?.diagnostics = text
        }
      }
    } catch {
      diagnostics = "Diagnostics unavailable: \(error.localizedDescription)"
    }
  }

  func refreshInstallStatus() {
    guard let session = manager?.connection as? NETunnelProviderSession else { return }
    do {
      try session.sendProviderMessage(Data("install-status".utf8)) { [weak self] data in
        guard let data, let status = try? JSONDecoder().decode(InstallStatus.self, from: data)
        else { return }
        Task { @MainActor [weak self] in self?.installStatus = status }
      }
    } catch {
      // The tunnel connection status already explains provider availability.
    }
  }

  func refreshBridgeStatus() {
    guard let session = manager?.connection as? NETunnelProviderSession else { return }
    do {
      try session.sendProviderMessage(Data("bridge-status".utf8)) { [weak self] data in
        guard let data, let status = try? JSONDecoder().decode(BridgeStatus.self, from: data)
        else { return }
        Task { @MainActor [weak self] in
          self?.bridgeStatus = status
          self?.bridgeStatusReceivedAt = .now
          self?.bridgeStatusIsStale = false
        }
      }
    } catch {
      // Staleness distinguishes an unavailable heartbeat from a current state.
    }
  }

  private func refreshConnectionStatus() {
    guard let manager else { return }
    let currentStatus = statusText(manager.connection.status)
    if currentStatus != "Disconnected" || !status.hasPrefix("Disconnected:") {
      status = currentStatus
    }
  }

  private func refreshBridgeStatusStaleness() {
    guard let bridgeStatusReceivedAt else {
      bridgeStatusIsStale = true
      return
    }
    bridgeStatusIsStale = Date.now.timeIntervalSince(bridgeStatusReceivedAt) > 8
  }

  private func loadManager() async {
    do {
      let managers = try await NETunnelProviderManager.loadAllFromPreferences()
      manager = managers.first
      if let tunnelProtocol = manager?.protocolConfiguration as? NETunnelProviderProtocol,
        let configuration = tunnelProtocol.providerConfiguration as? [String: String]
      {
        if remotePairingHost.isEmpty,
          let host = configuration["remotePairingTargetHost"],
          Self.isUsableRemotePairingHost(host)
        {
          remotePairingHost = host
        }
        if UInt16(remotePairingPort) == nil,
          let port = configuration["remotePairingTargetPort"]
        {
          remotePairingPort = port
        }
      }
      status = manager.map { statusText($0.connection.status) } ?? "Not configured"
    } catch {
      status = "Load failed: \(error.localizedDescription)"
    }
  }

  private func configurationDictionary() -> [String: String] {
    var configuration = [
      "relayURL": relayURL,
      "token": token,
      "deviceID": deviceID,
    ]
    if UInt16(remotePairingPort) != nil {
      configuration["remotePairingTargetPort"] = remotePairingPort
    }
    if !remotePairingHost.isEmpty {
      configuration["remotePairingTargetHost"] = remotePairingHost
    }
    return configuration
  }

  private func persistFields() {
    defaults.set(relayURL, forKey: "relayURL")
    defaults.set(token, forKey: "token")
    defaults.set(deviceID, forKey: "deviceID")
  }

  private func statusText(_ status: NEVPNStatus) -> String {
    switch status {
    case .connected: "Connected"
    case .connecting: "Connecting"
    case .disconnecting: "Disconnecting"
    case .reasserting: "Reconnecting"
    case .disconnected: "Disconnected"
    case .invalid: "Invalid"
    @unknown default: "Unknown"
    }
  }

  private func disconnectStatus(for connection: NEVPNConnection) async -> String {
    let error = await withCheckedContinuation { continuation in
      connection.fetchLastDisconnectError { error in
        continuation.resume(returning: error)
      }
    }
    guard let error else { return "Disconnected" }
    return "Disconnected: \(error.localizedDescription)"
  }

  private func startRemotePairingDiscovery() {
    let parameters = NWParameters.tcp
    parameters.includePeerToPeer = true
    let browser = NWBrowser(
      for: .bonjour(type: "_remotepairing._tcp", domain: nil),
      using: parameters
    )
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      Task { @MainActor [weak self] in
        self?.hasFreshRemotePairingListener = false
        for result in results {
          self?.resolveRemotePairing(result.endpoint)
        }
      }
    }
    browser.stateUpdateHandler = { [weak self] state in
      if case .failed(let error) = state {
        Task { @MainActor [weak self] in
          guard let self, self.remotePairingHost.isEmpty else { return }
          self.remotePairingPort = "Discovery failed: \(error.localizedDescription)"
        }
      }
    }
    browser.start(queue: DispatchQueue(label: "roampair.remotepairing.browser"))
    self.browser = browser
  }

  private func startNetworkMonitoring() {
    pathMonitor.pathUpdateHandler = { [weak self] path in
      Task { @MainActor [weak self] in
        self?.isUsingWiFi = path.status == .satisfied && path.usesInterfaceType(.wifi)
      }
    }
    pathMonitor.start(queue: DispatchQueue(label: "roampair.network.path"))
  }

  private func resolveRemotePairing(_ endpoint: NWEndpoint) {
    let connection = NWConnection(to: endpoint, using: .tcp)
    resolutionConnections.append(connection)
    connection.stateUpdateHandler = { [weak self, weak connection] state in
      guard let connection else { return }
      switch state {
      case .ready:
        let resolvedEndpoint = connection.currentPath?.remoteEndpoint
        Task { @MainActor [weak self] in
          guard let self else { return }
          if case .hostPort(let host, let port) = resolvedEndpoint {
            let candidateHost = String(describing: host)
            guard Self.isUsableRemotePairingHost(candidateHost) else {
              self.finishResolution(connection)
              return
            }
            self.remotePairingHost = candidateHost
            self.remotePairingPort = String(port.rawValue)
            self.hasFreshRemotePairingListener = true
            self.defaults.set(self.remotePairingHost, forKey: "remotePairingHost")
            self.defaults.set(self.remotePairingPort, forKey: "remotePairingPort")
          }
          self.finishResolution(connection)
        }
      case .failed, .cancelled:
        Task { @MainActor [weak self] in self?.finishResolution(connection) }
      default:
        break
      }
    }
    connection.start(queue: DispatchQueue(label: "roampair.remotepairing.resolve"))
  }

  private func finishResolution(_ connection: NWConnection) {
    connection.cancel()
    resolutionConnections.removeAll { $0 === connection }
  }

  private static func isUsableRemotePairingHost(_ rawHost: String) -> Bool {
    let host = rawHost.split(separator: "%", maxSplits: 1).first.map(String.init) ?? rawHost
    guard !host.isEmpty else { return false }
    return !host.hasPrefix("169.254.")
      && !host.hasPrefix("127.")
      && !host.hasPrefix("fe80:")
      && !host.hasPrefix("fd42:6462:7269:")
      && host != "::1"
  }
}
