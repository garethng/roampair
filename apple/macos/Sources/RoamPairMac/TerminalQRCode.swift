import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Security

enum BootstrapCode {
  static func generateToken() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
      throw CLIError.system("secure token generation failed")
    }
    return Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  static func terminalQRCode(for value: String) throws -> String {
    let filter = CIFilter.qrCodeGenerator()
    filter.message = Data(value.utf8)
    filter.correctionLevel = "M"
    guard let image = filter.outputImage else {
      throw CLIError.system("QR code generation failed")
    }

    let extent = image.extent.integral
    let width = Int(extent.width)
    let height = Int(extent.height)
    var pixels = [UInt8](repeating: 0, count: width * height)
    pixels.withUnsafeMutableBytes { buffer in
      CIContext(options: [.useSoftwareRenderer: true]).render(
        image,
        toBitmap: buffer.baseAddress!,
        rowBytes: width,
        bounds: extent,
        format: .L8,
        colorSpace: CGColorSpaceCreateDeviceGray()
      )
    }

    let quietZone = 2
    var lines: [String] = []
    for y in (-quietZone)..<(height + quietZone) {
      var line = ""
      var isBlack: Bool?
      for x in (-quietZone)..<(width + quietZone) {
        let black =
          x >= 0 && x < width && y >= 0 && y < height
          ? pixels[y * width + x] < 128
          : false
        if black != isBlack {
          line += black ? "\u{001B}[40m" : "\u{001B}[47m"
          isBlack = black
        }
        line += "  "
      }
      lines.append(line + "\u{001B}[0m")
    }
    return lines.joined(separator: "\n")
  }
}
