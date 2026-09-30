import AppKit

/// Shows the standard macOS About panel, but with real credits instead of
/// the bare name/version Xcode's default gives you — TLH's own About screen
/// at least named itself and its purpose, and the default panel here would
/// otherwise show blank credits since Info.plist has no copyright string.
public enum AboutPanel {
    @MainActor
    public static func show() {
        let tagline = NSAttributedString(
            string: "Lossless Audio Toolkit\n\n",
            attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)]
        )
        let body = NSAttributedString(
            string: "A macOS successor to Trader's Little Helper: encode/decode lossless "
                + "audio, create and verify checksums, and build and verify torrents for "
                + "release. Wraps flac, mac (Monkey's Audio), lame, shntool and mktorrent.",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]
        )
        let credits = NSMutableAttributedString(attributedString: tagline)
        credits.append(body)
        // Bundle.main has no real Info.plist when run via `swift run` (only
        // the packaged .app from scripts/build-app.sh has one), so fall back
        // to a sensible version string rather than showing a blank one.
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev build"
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .credits: credits,
            .applicationName: "Soundcheck",
            .applicationVersion: version,
        ])
    }
}
