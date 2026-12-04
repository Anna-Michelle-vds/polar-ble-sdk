import SwiftUI

@main
struct H10EcgRrApp: App {
    // The single PolarBleApi instance lives inside this manager for the whole app lifetime.
    @StateObject private var h10 = H10Manager()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(h10)
        }
    }
}
