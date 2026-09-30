import SwiftUI

/// The two entry points the executable target needs. Everything else in this
/// module stays internal so the tests can reach it with `@testable import`.
///
/// Takes `appState` from the caller instead of owning a private @StateObject
/// — the app-level menu bar (Format/Checksum/Torrent/Analysis/Tools) needs
/// to reach the same live instance to trigger sheets and run actions, and
/// that only works cleanly if SoundcheckApp itself owns it and hands it down.
public struct RootView: View {
    @ObservedObject var appState: AppState

    public init(appState: AppState) {
        self.appState = appState
    }

    public var body: some View {
        ContentView(appState: appState)
    }
}

public struct RootSettingsView: View {
    public init() {}

    public var body: some View {
        SettingsView()
    }
}
