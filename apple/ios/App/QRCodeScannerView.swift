import SwiftUI
import VisionKit

struct QRCodeScannerView: UIViewControllerRepresentable {
  let onScan: (String) -> Void
  let onFailure: (String) -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(onScan: onScan, onFailure: onFailure)
  }

  func makeUIViewController(context: Context) -> DataScannerViewController {
    let scanner = DataScannerViewController(
      recognizedDataTypes: [.barcode(symbologies: [.qr])],
      qualityLevel: .balanced,
      recognizesMultipleItems: false,
      isHighFrameRateTrackingEnabled: false,
      isPinchToZoomEnabled: true,
      isGuidanceEnabled: true,
      isHighlightingEnabled: true
    )
    scanner.delegate = context.coordinator
    DispatchQueue.main.async {
      do {
        try scanner.startScanning()
      } catch {
        context.coordinator.onFailure(error.localizedDescription)
      }
    }
    return scanner
  }

  func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

  static var isAvailable: Bool {
    DataScannerViewController.isSupported && DataScannerViewController.isAvailable
  }

  @MainActor
  final class Coordinator: NSObject, DataScannerViewControllerDelegate {
    let onScan: (String) -> Void
    let onFailure: (String) -> Void
    private var completed = false

    init(onScan: @escaping (String) -> Void, onFailure: @escaping (String) -> Void) {
      self.onScan = onScan
      self.onFailure = onFailure
    }

    func dataScanner(
      _ dataScanner: DataScannerViewController,
      didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      guard !completed else { return }
      for item in addedItems {
        guard case .barcode(let barcode) = item,
          let payload = barcode.payloadStringValue
        else { continue }
        completed = true
        dataScanner.stopScanning()
        onScan(payload)
        return
      }
    }

    func dataScanner(
      _ dataScanner: DataScannerViewController,
      becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable
    ) {
      guard !completed else { return }
      completed = true
      onFailure(error.localizedDescription)
    }
  }
}
