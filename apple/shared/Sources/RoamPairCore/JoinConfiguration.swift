import Foundation

public enum JoinConfigurationError: Error, Equatable {
  case invalidURL
  case unsupportedVersion(Int)
  case invalidRelayURL
  case missingCredentials
}

public struct JoinConfiguration: Codable, Equatable, Sendable {
  public static let currentVersion = 1

  public let version: Int
  public let relayURL: String
  public let token: String
  public let deviceID: String

  public init(relayURL: String, token: String, deviceID: String) throws {
    guard
      let relay = URL(string: relayURL),
      relay.scheme == "wss" || relay.scheme == "ws",
      relay.host != nil
    else {
      throw JoinConfigurationError.invalidRelayURL
    }
    guard !token.isEmpty, !deviceID.isEmpty else {
      throw JoinConfigurationError.missingCredentials
    }
    version = Self.currentVersion
    self.relayURL = relayURL
    self.token = token
    self.deviceID = deviceID
  }

  public init(joinURL: URL) throws {
    guard joinURL.scheme == "roampair", joinURL.host == "join" else {
      throw JoinConfigurationError.invalidURL
    }
    let encodedPayload = joinURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard let data = Data(base64URLString: encodedPayload) else {
      throw JoinConfigurationError.invalidURL
    }
    let decoded: JoinConfiguration
    do {
      decoded = try JSONDecoder().decode(JoinConfiguration.self, from: data)
    } catch {
      throw JoinConfigurationError.invalidURL
    }
    guard decoded.version == Self.currentVersion else {
      throw JoinConfigurationError.unsupportedVersion(decoded.version)
    }
    try self.init(
      relayURL: decoded.relayURL,
      token: decoded.token,
      deviceID: decoded.deviceID
    )
  }

  public func joinURL() throws -> URL {
    let payload = try JSONEncoder().encode(self).base64URLEncodedString()
    guard let url = URL(string: "roampair://join/\(payload)") else {
      throw JoinConfigurationError.invalidURL
    }
    return url
  }
}

extension Data {
  fileprivate init?(base64URLString: String) {
    var base64 =
      base64URLString
      .replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    let remainder = base64.count % 4
    if remainder != 0 {
      base64.append(String(repeating: "=", count: 4 - remainder))
    }
    self.init(base64Encoded: base64)
  }

  fileprivate func base64URLEncodedString() -> String {
    base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}
