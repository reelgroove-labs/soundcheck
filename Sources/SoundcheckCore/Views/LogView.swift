import SwiftUI

struct LogView: View {
    @ObservedObject var appState: AppState
    @Environment(\.colorScheme) private var colorScheme

    /// A plain black/white console read as a harsh "hole" in the window
    /// (28-09-2026 feedback). Soft blue-gray in light mode, warm dark slate
    /// in dark mode — distinct from the surrounding chrome without the
    /// stark contrast.
    private var logBackground: Color {
        colorScheme == .dark ? Color(red: 0x26/255, green: 0x2A/255, blue: 0x30/255)
                              : Color(red: 0xEE/255, green: 0xF2/255, blue: 0xF7/255)
    }
    private var logForeground: Color {
        colorScheme == .dark ? Color(red: 0xC7/255, green: 0xCC/255, blue: 0xD1/255)
                              : Color(red: 0x33/255, green: 0x47/255, blue: 0x5B/255)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(appState.log.isEmpty ? "Log output will appear here." : appState.log)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(appState.log.isEmpty ? .secondary : logForeground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(8)
                    .id("logBottom")
            }
            .onChange(of: appState.log) { _, _ in
                proxy.scrollTo("logBottom", anchor: .bottom)
            }
        }
        // Smaller default (was 160) so the action list above gets more of
        // the window's height by default on a 13" MacBook — still
        // user-resizable up to 220 by dragging the divider.
        .frame(minHeight: 80, idealHeight: 110, maxHeight: 220)
        .background(logBackground)
    }
}
