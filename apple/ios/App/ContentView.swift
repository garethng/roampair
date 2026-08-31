import RoamPairCore
import SwiftUI

struct ContentView: View {
  @EnvironmentObject private var model: TunnelModel
  @State private var isShowingScanner = false
  @State private var scannerError: String?

  private var version: String {
    let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
    return "v\(short ?? "?") (\(build ?? "?"))"
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("Connection") {
          VStack(alignment: .leading, spacing: 8) {
            Label(model.connectionHeadline, systemImage: connectionSymbol)
              .font(.headline)
              .foregroundStyle(connectionColor)
            Text(model.connectionDetail)
              .font(.subheadline)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
              ProgressView(value: model.connectionProgress, total: 1)
              Text("\(Int(model.connectionProgress * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 36, alignment: .trailing)
            }
          }
          .padding(.vertical, 4)

          LabeledContent("VPN", value: model.status)
          LabeledContent("Mac bridge", value: model.bridgeStateLabel)
          LabeledContent("Network", value: model.isUsingWiFi ? "Wi-Fi" : "Cellular or other")
          LabeledContent("RemotePairing port", value: model.remotePairingPort)
          LabeledContent("Listener", value: model.remotePairingSourceLabel)

          Button {
            guard QRCodeScannerView.isAvailable else {
              scannerError = "QR scanning is unavailable on this iPhone."
              return
            }
            isShowingScanner = true
          } label: {
            Label("Scan Mac QR code", systemImage: "qrcode.viewfinder")
          }

          Button("Save and connect") {
            Task { await model.saveAndConnect() }
          }
          .disabled(model.isBusy)
          Button("Disconnect", role: .destructive) {
            model.disconnect()
          }
        }

        Section("Next step") {
          Label {
            VStack(alignment: .leading, spacing: 4) {
              Text(model.nextStep.title)
                .font(.headline)
              Text(model.nextStep.detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
          } icon: {
            Image(systemName: model.nextStep.symbol)
              .foregroundStyle(nextStepColor)
          }
          .padding(.vertical, 4)
        }

        Section("Relay") {
          TextField("wss://device.example.com/v1/relay", text: $model.relayURL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          SecureField("Shared token", text: $model.token)
          TextField("Device ID", text: $model.deviceID)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }

        Section("Installation") {
          if let install = model.installStatus {
            LabeledContent("App", value: install.displayName)
            LabeledContent("Package", value: install.packageName)
            LabeledContent("Version", value: versionLabel(install))
            LabeledContent("Status", value: install.status)
            ProgressView(value: Double(install.percent), total: 100) {
              Text(stageLabel(install.stage))
            } currentValueLabel: {
              Text("\(install.percent)%")
            }
          } else {
            Text("No installation activity")
              .foregroundStyle(.secondary)
          }
        }

        Section {
          LabeledContent("Build", value: version)
        }

        Section("Provider diagnostics") {
          Text(model.diagnostics)
            .font(.system(.caption2, design: .monospaced))
            .textSelection(.enabled)
          Button("Refresh") {
            model.refreshDiagnostics()
          }
        }
      }
      .navigationTitle("RoamPair")
      .sheet(isPresented: $isShowingScanner) {
        NavigationStack {
          QRCodeScannerView { value in
            isShowingScanner = false
            Task { await model.importAndConnect(value) }
          } onFailure: { message in
            isShowingScanner = false
            scannerError = message
          }
          .ignoresSafeArea(edges: .bottom)
          .navigationTitle("Scan Mac QR code")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("Cancel") { isShowingScanner = false }
            }
          }
        }
      }
      .alert("Scanner unavailable", isPresented: scannerErrorBinding) {
        Button("OK", role: .cancel) {}
      } message: {
        Text(scannerError ?? "Unknown scanner error")
      }
    }
  }

  private var scannerErrorBinding: Binding<Bool> {
    Binding(
      get: { scannerError != nil },
      set: { if !$0 { scannerError = nil } }
    )
  }

  private var connectionSymbol: String {
    if model.needsWiFiAction { return "wifi" }
    if model.isWarmingOnWiFi { return "arrow.clockwise" }
    if model.bridgeStatus?.isReady == true && !model.bridgeStatusIsStale {
      return "checkmark.circle.fill"
    }
    return "network"
  }

  private var connectionColor: Color {
    if model.needsWiFiAction { return .orange }
    if model.bridgeStatus?.isReady == true && !model.bridgeStatusIsStale { return .green }
    return .primary
  }

  private var nextStepColor: Color {
    switch model.nextStep.tone {
    case .normal: .blue
    case .attention: .orange
    case .success: .green
    }
  }

  private func versionLabel(_ status: InstallStatus) -> String {
    switch (status.shortVersion.isEmpty, status.buildVersion.isEmpty) {
    case (false, false): "\(status.shortVersion) (\(status.buildVersion))"
    case (false, true): status.shortVersion
    case (true, false): status.buildVersion
    case (true, true): "Unknown"
    }
  }

  private func stageLabel(_ stage: InstallStage) -> String {
    switch stage {
    case .preparing: "Preparing"
    case .uploading: "Uploading"
    case .installing: "Installing"
    case .verifying: "Verifying"
    case .completed: "Completed"
    case .failed: "Failed"
    }
  }
}
