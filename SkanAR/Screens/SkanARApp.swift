import SwiftUI

@main
struct SkanARApp: App {
    @StateObject private var store = ScanStore()

    var body: some Scene {
        WindowGroup {
            LibraryScreen().environmentObject(store)
        }
    }
}
