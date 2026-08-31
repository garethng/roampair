import SwiftUI

@main
struct RoamPairApp: App {
  @StateObject private var model = TunnelModel()

  var body: some Scene {
    WindowGroup {
      ContentView()
        .environmentObject(model)
    }
  }
}
