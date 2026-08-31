import Foundation

public enum ControlAction: String, Codable, Sendable {
  case peerReady = "peer.ready"
}

public struct ControlMessage: Codable, Sendable, Equatable {
  public let action: ControlAction
  public let generation: UUID

  public init(
    action: ControlAction,
    generation: UUID = UUID()
  ) {
    self.action = action
    self.generation = generation
  }

  public func frame() throws -> BridgeFrame {
    BridgeFrame(kind: .control, payload: try JSONEncoder().encode(self))
  }

  public static func decode(_ frame: BridgeFrame) throws -> ControlMessage {
    try JSONDecoder().decode(ControlMessage.self, from: frame.payload)
  }
}
