import Foundation

public enum InstallStage: String, Codable, Sendable {
  case preparing
  case uploading
  case installing
  case verifying
  case completed
  case failed
}

public struct InstallStatus: Codable, Sendable, Equatable {
  public static let transportPort: UInt16 = 51_889

  public let stage: InstallStage
  public let percent: Int
  public let status: String
  public let displayName: String
  public let packageName: String
  public let bundleIdentifier: String
  public let shortVersion: String
  public let buildVersion: String
  public let updatedAt: String

  enum CodingKeys: String, CodingKey {
    case stage
    case percent
    case status
    case displayName = "display_name"
    case packageName = "package_name"
    case bundleIdentifier = "bundle_identifier"
    case shortVersion = "short_version"
    case buildVersion = "build_version"
    case updatedAt = "updated_at"
  }

  public init(
    stage: InstallStage,
    percent: Int,
    status: String,
    displayName: String,
    packageName: String,
    bundleIdentifier: String,
    shortVersion: String,
    buildVersion: String,
    updatedAt: String
  ) {
    self.stage = stage
    self.percent = percent
    self.status = status
    self.displayName = displayName
    self.packageName = packageName
    self.bundleIdentifier = bundleIdentifier
    self.shortVersion = shortVersion
    self.buildVersion = buildVersion
    self.updatedAt = updatedAt
  }

  public static func decodeIPv6UDPPacket(_ packet: Data) -> InstallStatus? {
    decodeIPv6UDPJSON(packet, destinationPort: transportPort, as: InstallStatus.self)
  }
}
