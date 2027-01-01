import AppKit
import SwiftUI

/// The app's own line icons: 24-unit drawings with a round stroke, the same
/// ones as in the design. macOS reads SVG itself, so each is made once per
/// stroke width and tinted like an SF Symbol.
enum Glyph: String {
    case tunnel, terminal, share, files, host, laptop, key, snippets, shield, gear, sliders, plus, search, funnel, check, retry, pause, warning, open, copy,
         split, info, ports, right, down, back, close, window, sidebar, bell, keyboard, spark, look, eye, log, edit, enter, play, more,
         lock, clock, offline, bolt, qr, trash, download, grip,
         file, upload, newFolder, up, here, robot,
         workspace, home, hop, arrow, alert, box, stack, disk, sase, network

    private var shapes: String {
        switch self {
        case .sase: return #"<path d="M7 18a4.500 4.500 0 0 1-.6-8.960 6 6 0 0 1 11.500 1.460A3.800 3.800 0 0 1 17.500 18z"/><path d="m9.500 13 1.800 1.800 3.400-3.400"/>"#
        case .network: return #"<rect x="9" y="3" width="6" height="5" rx="1.2"/><rect x="3" y="16" width="6" height="5" rx="1.2"/><rect x="15" y="16" width="6" height="5" rx="1.2"/><path d="M12 8v4M6 16v-2.500a1.500 1.500 0 0 1 1.500-1.500h9a1.500 1.500 0 0 1 1.500 1.500V16"/>"#
        case .stack: return #"<path d="m12 3 9 5-9 5-9-5z"/><path d="m3 12.5 9 5 9-5"/><path d="m3 17 9 5 9-5"/>"#
        case .disk: return #"<path d="M4 6c0-1.700 3.600-3 8-3s8 1.300 8 3-3.600 3-8 3-8-1.300-8-3z"/><path d="M4 6v12c0 1.700 3.600 3 8 3s8-1.300 8-3V6"/><path d="M4 12c0 1.700 3.600 3 8 3s8-1.300 8-3"/>"#
        case .box: return #"<path d="M12 3 4 7v10l8 4 8-4V7z"/><path d="m4 7 8 4 8-4M12 11v10"/>"#
        case .tunnel: return #"<path d="M3 20V12a9 9 0 0 1 18 0v8"/><path d="M8 20v-7a4 4 0 0 1 8 0v7"/><path d="M2 20h20"/>"#
        case .terminal: return #"<rect x="3" y="4" width="18" height="16" rx="3"/><path d="m7 9 3 3-3 3"/><path d="M13 15h4"/>"#
        case .share: return #"<circle cx="12" cy="12" r="9"/><path d="M3 12h18"/><path d="M12 3c3 3 3.6 6 3.6 9s-.6 6-3.6 9c-3-3-3.6-6-3.6-9S9 6 12 3z"/>"#
        case .files: return #"<path d="M3 7a2 2 0 0 1 2-2h4l2 2.5h8a2 2 0 0 1 2 2V17a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>"#
        case .host: return #"<rect x="3" y="4" width="18" height="7" rx="2"/><rect x="3" y="13" width="18" height="7" rx="2"/><path d="M7 7.5h.01M7 16.5h.01"/>"#
        case .laptop: return #"<rect x="5" y="5" width="14" height="10" rx="1.500"/><path d="M2 19h20"/>"#
        case .key: return #"<circle cx="8" cy="15" r="4"/><path d="m11 12 8-8"/><path d="m16 7 3 3"/>"#
        case .snippets: return #"<path d="m8 7-5 5 5 5"/><path d="m16 7 5 5-5 5"/>"#
        case .shield: return #"<path d="M12 3 5 6v6c0 4.5 3 7.5 7 9 4-1.500 7-4.500 7-9V6z"/><path d="m9 12 2 2 4-4"/>"#
        case .gear: return #"<path d="M12.220 2h-.44a2 2 0 0 0-2 2v.18a2 2 0 0 1-1 1.730l-.43.25a2 2 0 0 1-2 0l-.15-.08a2 2 0 0 0-2.730.73l-.22.38a2 2 0 0 0 .73 2.730l.15.1a2 2 0 0 1 1 1.720v.51a2 2 0 0 1-1 1.740l-.15.09a2 2 0 0 0-.73 2.730l.22.38a2 2 0 0 0 2.730.73l.15-.08a2 2 0 0 1 2 0l.43.25a2 2 0 0 1 1 1.730V20a2 2 0 0 0 2 2h.44a2 2 0 0 0 2-2v-.18a2 2 0 0 1 1-1.730l.43-.25a2 2 0 0 1 2 0l.15.08a2 2 0 0 0 2.730-.73l.22-.39a2 2 0 0 0-.73-2.730l-.15-.08a2 2 0 0 1-1-1.740v-.5a2 2 0 0 1 1-1.740l.15-.09a2 2 0 0 0 .73-2.730l-.22-.38a2 2 0 0 0-2.730-.73l-.15.08a2 2 0 0 1-2 0l-.43-.25a2 2 0 0 1-1-1.730V4a2 2 0 0 0-2-2z"/><circle cx="12" cy="12" r="3"/>"#
        case .sliders: return #"<path d="M4 7h9M17 7h3M4 17h3M11 17h9"/><circle cx="15" cy="7" r="2"/><circle cx="9" cy="17" r="2"/>"#
        case .plus: return #"<path d="M12 5v14M5 12h14"/>"#
        case .search: return #"<circle cx="11" cy="11" r="6.500"/><path d="m16 16 4.500 4.500"/>"#
        case .funnel: return #"<path d="M4 7h16M7 12h10M10 17h4"/>"#
        case .check: return #"<path d="m5 12.500 4.500 4.500L19 7.500"/>"#
        case .retry: return #"<path d="M20 11a8 8 0 0 0-14.500-3.500L3 10"/><path d="M3 5v5h5"/><path d="M4 13a8 8 0 0 0 14.500 3.500L21 14"/><path d="M21 19v-5h-5"/>"#
        case .pause: return #"<path d="M9 6v12M15 6v12"/>"#
        case .warning: return #"<path d="M12 4 2.800 20h18.400z"/><path d="M12 10v4.500M12 17.300v.01"/>"#
        case .open: return #"<path d="M14 4h6v6"/><path d="M20 4 11 13"/><path d="M18 14v4a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h4"/>"#
        case .copy: return #"<rect x="8" y="8" width="12" height="12" rx="2.500"/><path d="M16 8V6a2 2 0 0 0-2-2H6a2 2 0 0 0-2 2v8a2 2 0 0 0 2 2h2"/>"#
        case .split: return #"<rect x="3" y="5" width="18" height="14" rx="2.500"/><path d="M12 5v14"/>"#
        case .info: return #"<circle cx="12" cy="12" r="9"/><path d="M12 11v5M12 8v.01"/>"#
        case .ports: return #"<path d="M4 12h11"/><path d="m11 8 4 4-4 4"/><path d="M20 5v14"/>"#
        case .right: return #"<path d="m9 6 6 6-6 6"/>"#
        case .down: return #"<path d="m6 9 6 6 6-6"/>"#
        case .back: return #"<path d="m15 6-6 6 6 6"/>"#
        case .close: return #"<path d="m7 7 10 10M17 7 7 17"/>"#
        case .window: return #"<rect x="3" y="7" width="13" height="12" rx="2.500"/><path d="M8 7V6a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2h-3"/>"#
        case .sidebar: return #"<rect x="3" y="5" width="18" height="14" rx="2.500"/><path d="M9 5v14"/>"#
        case .bell: return #"<path d="M6 16v-5a6 6 0 0 1 12 0v5l1.500 2h-15z"/><path d="M10 21h4"/>"#
        case .keyboard: return #"<rect x="2" y="6" width="20" height="12" rx="2.500"/><path d="M6 10h.01M10 10h.01M14 10h.01M18 10h.01M8 14h8"/>"#
        case .spark: return #"<path d="M12 3v5M12 16v5M3 12h5M16 12h5M6 6l3 3M15 15l3 3M18 6l-3 3M9 15l-3 3"/>"#
        case .eye: return #"<path d="M2.500 12C5 7.500 8.500 5.500 12 5.500s7 2 9.500 6.500c-2.500 4.500-6 6.500-9.500 6.500S5 16.500 2.500 12z"/><circle cx="12" cy="12" r="2.500"/>"#
        case .look: return #"<path d="M12 4a8 8 0 0 0 0 16z" fill="currentColor"/><circle cx="12" cy="12" r="8"/>"#
        case .log: return #"<path d="M5 6h14M5 12h14M5 18h9"/>"#
        case .edit: return #"<path d="m4 20 1-4L16 5l3 3L8 19z"/>"#
        case .enter: return #"<path d="M20 6v6a2 2 0 0 1-2 2H5"/><path d="m9 10-4 4 4 4"/>"#
        case .play: return #"<path d="M8 5.500v13l10.500-6.500z"/>"#
        case .more: return #"<circle cx="5" cy="12" r="1"/><circle cx="12" cy="12" r="1"/><circle cx="19" cy="12" r="1"/>"#
        case .lock: return #"<rect x="5" y="10.500" width="14" height="9.500" rx="2.500"/><path d="M8.500 10.500V8a3.500 3.500 0 0 1 7 0v2.500"/>"#
        case .clock: return #"<circle cx="12" cy="12" r="9"/><path d="M12 7v5l3.500 2"/>"#
        case .offline: return #"<path d="M4 9.500a12 12 0 0 1 16 0"/><path d="M7.500 13a7 7 0 0 1 9 0"/><path d="M12 17v.01"/><path d="M4 4l16 16"/>"#
        case .bolt: return #"<path d="M13 3 5 13.500h6L10.500 21 19 10h-6.500z"/>"#
        case .qr: return #"<rect x="4" y="4" width="6" height="6" rx="1"/><rect x="14" y="4" width="6" height="6" rx="1"/><rect x="4" y="14" width="6" height="6" rx="1"/><path d="M14 14h2v2M20 14v.01M20 18v2h-4M14 20v.01"/>"#
        case .trash: return #"<path d="M5 7h14M10 7V5h4v2M7 7l1 13h8l1-13"/>"#
        case .file: return #"<path d="M6 3h8l4 4v14H6z"/><path d="M14 3v4h4"/>"#
        case .upload: return #"<path d="M12 16V5M7 9l5-5 5 5M5 20h14"/>"#
        case .newFolder: return #"<path d="M21 11V9a2 2 0 0 0-2-2h-8L9 5H5a2 2 0 0 0-2 2v10a2 2 0 0 0 2 2h7M18 14v6M15 17h6"/>"#
        case .up: return #"<path d="M12 19V5M6 11l6-6 6 6"/>"#
        case .here: return #"<path d="M4 5v9a2 2 0 0 0 2 2h13M15 12l4 4-4 4"/>"#
        case .robot: return #"<rect x="4" y="8" width="16" height="11" rx="3"/><path d="M12 8V4M9 13v.01M15 13v.01M2 13v2M22 13v2"/>"#
        case .workspace: return #"<rect x="3" y="4" width="8" height="16" rx="2"/><rect x="14" y="4" width="7" height="7" rx="2"/><rect x="14" y="14" width="7" height="6" rx="2"/>"#
        case .home: return #"<path d="m4 11 8-7 8 7"/><path d="M6 10v10h12V10"/>"#
        case .hop: return #"<circle cx="5" cy="12" r="2.200"/><circle cx="12" cy="12" r="2.200"/><circle cx="19" cy="12" r="2.200"/><path d="M7.200 12h2.600M14.200 12h2.600"/>"#
        case .arrow: return #"<path d="M4 12h15"/><path d="m14 7 5 5-5 5"/>"#
        case .alert: return #"<path d="M12 6v7"/><path d="M12 17.500h.01"/>"#
        case .grip: return #"<path d="M9 6h.01M9 12h.01M9 18h.01M15 6h.01M15 12h.01M15 18h.01"/>"#
        case .download: return #"<path d="M12 4v11"/><path d="m7.500 11 4.500 4.500 4.500-4.500"/><path d="M5 20h14"/>"#
        }
    }

    @MainActor private static var made: [String: NSImage] = [:]

    @MainActor func image(size: CGFloat, weight: CGFloat) -> NSImage {
        let id = "\(rawValue)/\(size)/\(weight)"
        if let i = Self.made[id] { return i }
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="\#(size)" height="\#(size)" viewBox="0 0 24 24" fill="none" stroke="black" stroke-width="\#(weight)" stroke-linecap="round" stroke-linejoin="round">\#(shapes)</svg>"#
        let i = NSImage(data: Data(svg.replacingOccurrences(of: "currentColor", with: "black").utf8)) ?? NSImage()
        i.size = NSSize(width: size, height: size)
        i.isTemplate = true
        Self.made[id] = i
        return i
    }
}

/// One icon, in the colour of the text around it.
struct Icon: View {
    let glyph: Glyph
    var size: CGFloat = 16
    var weight: CGFloat = 1.8

    init(_ glyph: Glyph, _ size: CGFloat = 16, weight: CGFloat = 1.8) {
        self.glyph = glyph
        self.size = size
        self.weight = weight
    }

    var body: some View {
        Image(nsImage: glyph.image(size: size, weight: weight))
            .renderingMode(.template)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
