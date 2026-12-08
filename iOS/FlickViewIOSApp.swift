import SwiftUI

@main
struct FlickViewIOSApp: App {
    @StateObject private var session = IOSSession()

    var body: some Scene {
        WindowGroup {
            IOSRootView()
                .environmentObject(session)
                .environmentObject(session.theme)
                .preferredColorScheme(session.theme.effectiveScheme)
                .onOpenURL { session.openIncoming($0) }
        }
    }
}
