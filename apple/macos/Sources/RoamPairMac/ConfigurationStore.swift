import Darwin
import Foundation
import RoamPairCore

enum ConfigurationStore {
  private static let directoryName = "RoamPair"
  private static let fileName = "config.json"

  static var fileURL: URL {
    URL(fileURLWithPath: invokingUserHomeDirectory, isDirectory: true)
      .appendingPathComponent("Library/Application Support", isDirectory: true)
      .appendingPathComponent(directoryName, isDirectory: true)
      .appendingPathComponent(fileName)
  }

  static func load() throws -> JoinConfiguration {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      throw CLIError.configuration(
        "RoamPair is not configured. Run: roampair-mac setup <wss-relay-url> [device-id]"
      )
    }
    do {
      let stored = try JSONDecoder().decode(
        JoinConfiguration.self,
        from: Data(contentsOf: fileURL)
      )
      guard stored.version == JoinConfiguration.currentVersion else {
        throw CLIError.configuration("unsupported configuration version: \(stored.version)")
      }
      return try JoinConfiguration(
        relayURL: stored.relayURL,
        token: stored.token,
        deviceID: stored.deviceID
      )
    } catch let error as CLIError {
      throw error
    } catch {
      throw CLIError.configuration("cannot read \(fileURL.path): \(error.localizedDescription)")
    }
  }

  static func save(_ configuration: JoinConfiguration) throws {
    let directory = fileURL.deletingLastPathComponent()
    do {
      try FileManager.default.createDirectory(
        at: directory,
        withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700]
      )
      chmod(directory.path, 0o700)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      try encoder.encode(configuration).write(to: fileURL, options: .atomic)
      guard chmod(fileURL.path, 0o600) == 0 else {
        throw CLIError.system("cannot protect \(fileURL.path): \(String(cString: strerror(errno)))")
      }
    } catch let error as CLIError {
      throw error
    } catch {
      throw CLIError.system("cannot save \(fileURL.path): \(error.localizedDescription)")
    }
  }

  static var exists: Bool {
    FileManager.default.fileExists(atPath: fileURL.path)
  }

  private static var invokingUserHomeDirectory: String {
    if getuid() == 0,
      let sudoUser = ProcessInfo.processInfo.environment["SUDO_USER"],
      !sudoUser.isEmpty,
      sudoUser != "root",
      let passwordEntry = getpwnam(sudoUser)
    {
      return String(cString: passwordEntry.pointee.pw_dir)
    }
    return FileManager.default.homeDirectoryForCurrentUser.path
  }
}
