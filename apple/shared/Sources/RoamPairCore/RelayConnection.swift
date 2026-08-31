import Foundation

public enum RelayRole: String, Sendable {
  case mac
  case ios
}

public struct RelayConfiguration: Sendable {
  public let url: URL
  public let token: String
  public let deviceID: String
  public let role: RelayRole

  public init(url: URL, token: String, deviceID: String, role: RelayRole) {
    self.url = url
    self.token = token
    self.deviceID = deviceID
    self.role = role
  }

  fileprivate func request() throws -> URLRequest {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
      throw URLError(.badURL)
    }
    var items = components.queryItems ?? []
    items.append(URLQueryItem(name: "device", value: deviceID))
    items.append(URLQueryItem(name: "role", value: role.rawValue))
    components.queryItems = items
    guard let finalURL = components.url else { throw URLError(.badURL) }
    var request = URLRequest(url: finalURL)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }
}

public struct RelayStatistics: Sendable, Equatable {
  public let sentFrames: UInt64
  public let sentBytes: UInt64
  public let receivedFrames: UInt64
  public let receivedBytes: UInt64
  public let sequenceGapEvents: UInt64
  public let reconnects: UInt64
  public let lastSendMilliseconds: UInt64
  public let maximumSendMilliseconds: UInt64

  public var summary: String {
    "sent=\(sentFrames)/\(sentBytes)B recv=\(receivedFrames)/\(receivedBytes)B "
      + "gaps=\(sequenceGapEvents) reconnects=\(reconnects) "
      + "sendMs=\(lastSendMilliseconds)/\(maximumSendMilliseconds)max"
  }
}

public actor RelayConnection {
  private let sendTimeout: Duration = .seconds(30)
  private let maximumInFlightDataBytes: Int
  private let configuration: RelayConfiguration
  private var session: URLSession?
  private var task: URLSessionWebSocketTask?
  private var isClosed = false
  private var nextSendSequence: UInt16 = 1
  private var expectedReceiveSequence: UInt16?
  private var sentFrames: UInt64 = 0
  private var sentBytes: UInt64 = 0
  private var receivedFrames: UInt64 = 0
  private var receivedBytes: UInt64 = 0
  private var sequenceGapEvents: UInt64 = 0
  private var reconnects: UInt64 = 0
  private var lastSendMilliseconds: UInt64 = 0
  private var maximumSendMilliseconds: UInt64 = 0
  private var inFlightDataBytes = 0
  private var inFlightFrames: [UInt16: Int] = [:]
  private var flowWaiters: [CheckedContinuation<Void, Never>] = []

  public init(
    configuration: RelayConfiguration,
    maximumInFlightDataBytes: Int = 1 * 1024 * 1024
  ) {
    self.configuration = configuration
    self.maximumInFlightDataBytes = maximumInFlightDataBytes
  }

  public func connect() throws {
    guard task == nil else { return }
    isClosed = false
    try createTask()
  }

  private func createTask() throws {
    let session = URLSession(configuration: .ephemeral)
    let task = session.webSocketTask(with: try configuration.request())
    self.session = session
    self.task = task
    task.resume()
  }

  public func send(_ frame: BridgeFrame) async throws {
    let sequence = nextSendSequence
    nextSendSequence = sequence == UInt16.max ? 1 : sequence + 1
    let encoded = frame.withSequence(sequence).encoded()
    if frame.kind.isFlowControlled {
      await waitForFlowCapacity(encoded.count)
    }
    while !Task.isCancelled {
      let current = try connectedTask()
      do {
        let started = ContinuousClock.now
        try await sendWithTimeout(.data(encoded), using: current)
        let duration = started.duration(to: .now)
        let milliseconds =
          UInt64(max(0, duration.components.seconds * 1_000))
          + UInt64(max(0, duration.components.attoseconds / 1_000_000_000_000_000))
        sentFrames += 1
        sentBytes += UInt64(encoded.count)
        lastSendMilliseconds = milliseconds
        maximumSendMilliseconds = max(maximumSendMilliseconds, milliseconds)
        if frame.kind.isFlowControlled {
          inFlightDataBytes += encoded.count
          inFlightFrames[sequence] = encoded.count
        }
        return
      } catch {
        try await recover(from: current)
      }
    }
    throw CancellationError()
  }

  public func receive() async throws -> BridgeFrame {
    while !Task.isCancelled {
      let current = try connectedTask()
      do {
        let message = try await current.receive()
        switch message {
        case .data(let data):
          let frame = try BridgeFrame(encoded: data)
          receivedFrames += 1
          receivedBytes += UInt64(data.count)
          if frame.sequence != 0 {
            if let expectedReceiveSequence, expectedReceiveSequence != frame.sequence {
              sequenceGapEvents += 1
            }
            expectedReceiveSequence = frame.sequence == UInt16.max ? 1 : frame.sequence + 1
          }
          if frame.kind == .flowAcknowledgement {
            guard let acknowledgedSequence = frame.acknowledgedSequence else {
              throw BridgeFrameError.invalidPacket
            }
            releaseFlowCapacity(acknowledgedSequence)
            continue
          }
          if frame.kind.isFlowControlled {
            try await send(BridgeFrame.flowAcknowledgement(for: frame.sequence))
          }
          return frame
        case .string: throw BridgeFrameError.invalidPacket
        @unknown default: throw BridgeFrameError.invalidPacket
        }
      } catch let error as BridgeFrameError {
        throw error
      } catch {
        try await recover(from: current)
      }
    }
    throw CancellationError()
  }

  public func disconnect() {
    isClosed = true
    task?.cancel(with: .goingAway, reason: nil)
    task = nil
    session?.invalidateAndCancel()
    session = nil
    inFlightDataBytes = 0
    inFlightFrames.removeAll()
    resumeFlowWaiters()
  }

  private func waitForFlowCapacity(_ byteCount: Int) async {
    while inFlightDataBytes + byteCount > maximumInFlightDataBytes {
      await withCheckedContinuation { continuation in
        flowWaiters.append(continuation)
      }
    }
  }

  private func releaseFlowCapacity(_ sequence: UInt16) {
    guard let byteCount = inFlightFrames.removeValue(forKey: sequence) else { return }
    inFlightDataBytes -= byteCount
    resumeFlowWaiters()
  }

  private func resumeFlowWaiters() {
    let waiters = flowWaiters
    flowWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  public func statistics() -> RelayStatistics {
    RelayStatistics(
      sentFrames: sentFrames,
      sentBytes: sentBytes,
      receivedFrames: receivedFrames,
      receivedBytes: receivedBytes,
      sequenceGapEvents: sequenceGapEvents,
      reconnects: reconnects,
      lastSendMilliseconds: lastSendMilliseconds,
      maximumSendMilliseconds: maximumSendMilliseconds
    )
  }

  private func connectedTask() throws -> URLSessionWebSocketTask {
    guard !isClosed, let task else { throw URLError(.cancelled) }
    return task
  }

  private func recover(from failedTask: URLSessionWebSocketTask) async throws {
    if task === failedTask {
      failedTask.cancel(with: .goingAway, reason: nil)
      task = nil
      session?.invalidateAndCancel()
      session = nil
      inFlightDataBytes = 0
      inFlightFrames.removeAll()
      resumeFlowWaiters()
    }
    try await Task.sleep(for: .milliseconds(500))
    guard !isClosed else { throw URLError(.cancelled) }
    if task == nil {
      try createTask()
      reconnects += 1
    }
  }

  private func sendWithTimeout(
    _ message: URLSessionWebSocketTask.Message,
    using current: URLSessionWebSocketTask
  ) async throws {
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        try await current.send(message)
      }
      group.addTask { [sendTimeout] in
        try await Task.sleep(for: sendTimeout)
        current.cancel(with: .goingAway, reason: nil)
        throw URLError(.timedOut)
      }
      guard let result = try await group.next() else {
        throw URLError(.unknown)
      }
      group.cancelAll()
      return result
    }
  }
}

extension BridgeFrameKind {
  fileprivate var isFlowControlled: Bool {
    switch self {
    case .ipv4, .ipv6, .packetBatch, .compressedPacketBatch:
      true
    case .control, .diagnostic, .flowAcknowledgement:
      false
    }
  }
}
