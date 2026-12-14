import Foundation

struct AppShortcut: Identifiable, Hashable, Codable {
    var id: String
    var name: String
    var symbolName: String
    var androidPackage: String
    var webOSAppID: String
    var tizenAppID: String

    static let youtube = AppShortcut(
        id: "youtube", name: "YouTube", symbolName: "play.rectangle.fill",
        androidPackage: "com.google.android.youtube.tv",
        webOSAppID: "youtube.leanback.v4",
        tizenAppID: "111299001912")

    static let netflix = AppShortcut(
        id: "netflix", name: "Netflix", symbolName: "n.square.fill",
        androidPackage: "com.netflix.ninja",
        webOSAppID: "netflix",
        tizenAppID: "11091000000")

    static let primeVideo = AppShortcut(
        id: "prime", name: "Prime Video", symbolName: "v.square.fill",
        androidPackage: "com.amazon.amazonvideo.livingroom",
        webOSAppID: "com.amazonbs.massic",
        tizenAppID: "3201512006968")

    static let spotify = AppShortcut(
        id: "spotify", name: "Spotify", symbolName: "music.note",
        androidPackage: "com.spotify.tv.android",
        webOSAppID: "spotifyapp-tv",
        tizenAppID: "rJmYKm7sCL.Spotify")

    static let browser = AppShortcut(
        id: "browser", name: "Browser", symbolName: "safari",
        androidPackage: "com.google.android.tv.frameworkpackage.stubs",
        webOSAppID: "com.webos.app.browser",
        tizenAppID: "org.tizen.browser")

    static let settings = AppShortcut(
        id: "settings", name: "Settings", symbolName: "gearshape.fill",
        androidPackage: "com.android.tv.settings",
        webOSAppID: "com.webos.app.settings",
        tizenAppID: "org.tizen.settings")

    static let standard: [AppShortcut] = [.youtube, .netflix, .primeVideo, .spotify, .browser, .settings]
}
