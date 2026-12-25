import SwiftUI

@main
struct SkanARApp: App {
    @StateObject private var store = ScanStore()

    var body: some Scene {
        WindowGroup {
            #if targetEnvironment(simulator)
            PreviewRoot(screen: UserDefaults.standard.string(forKey: "screen") ?? "home")
            #else
            HomeScreen().environmentObject(store)
            #endif
        }
    }
}
