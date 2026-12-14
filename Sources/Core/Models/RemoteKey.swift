import Foundation

enum RemoteKey: String, CaseIterable, Codable, Identifiable {
    case power
    case volumeUp, volumeDown, mute
    case channelUp, channelDown
    case home, back, menu, ok, source, info, search
    case up, down, left, right
    case playPause, stop, rewind, fastForward

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .power: return "power"
        case .volumeUp: return "speaker.wave.2.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .mute: return "speaker.slash.fill"
        case .channelUp: return "chevron.up.2"
        case .channelDown: return "chevron.down.2"
        case .home: return "house.fill"
        case .back: return "arrowshape.turn.up.left.fill"
        case .menu: return "line.3.horizontal"
        case .ok: return "circle.fill"
        case .source: return "tv"
        case .info: return "info.circle.fill"
        case .search: return "magnifyingglass"
        case .up: return "chevron.up"
        case .down: return "chevron.down"
        case .left: return "chevron.left"
        case .right: return "chevron.right"
        case .playPause: return "playpause.fill"
        case .stop: return "stop.fill"
        case .rewind: return "backward.fill"
        case .fastForward: return "forward.fill"
        }
    }

    var label: String {
        switch self {
        case .power: return "Power"
        case .volumeUp: return "Vol +"
        case .volumeDown: return "Vol −"
        case .mute: return "Mute"
        case .channelUp: return "Ch +"
        case .channelDown: return "Ch −"
        case .home: return "Home"
        case .back: return "Back"
        case .menu: return "Menu"
        case .ok: return "OK"
        case .source: return "Source"
        case .info: return "Info"
        case .search: return "Search"
        case .up, .down, .left, .right: return rawValue.uppercased()
        case .playPause: return "Play/Pause"
        case .stop: return "Stop"
        case .rewind: return "Rew"
        case .fastForward: return "FF"
        }
    }
}
