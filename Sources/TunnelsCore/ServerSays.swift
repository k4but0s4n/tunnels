import Foundation

/// What a program on a server may ask of this Mac through the terminal's
/// text. Anything shown in a session can hold such a request, also a file
/// printed with `cat`, so nothing here trusts who sent it.
public enum ServerSays {
    /// The most that a server can put on the clipboard at once.
    public static let clipboardLimit = 1_000_000

    /// OSC 52, "put this on the clipboard" (vim, tmux): the text to copy, or
    /// nil to do nothing. The same request can ask to *read* the clipboard;
    /// that is never answered.
    ///
    /// Control characters other than tabs and line breaks are taken out: an
    /// escape in pasted text could end the terminal's own paste brackets.
    public static func clipboard(_ data: some Collection<UInt8>) -> String? {
        guard data.count <= clipboardLimit * 4 / 3 + 64,
              let split = data.firstIndex(of: UInt8(ascii: ";")) else { return nil }
        let payload = Data(data[data.index(after: split)...])
        guard !payload.isEmpty, payload != Data("?".utf8),
              let decoded = Data(base64Encoded: payload), decoded.count <= clipboardLimit,
              let text = String(data: decoded, encoding: .utf8) else { return nil }
        var clean = String.UnicodeScalarView()
        for u in text.unicodeScalars where u == "\n" || u == "\t" || u == "\r" || u.properties.generalCategory != .control {
            clean.append(u)
        }
        return clean.isEmpty ? nil : String(clean)
    }

    /// A link clicked in a session: only web pages open. A file path would be
    /// one on this Mac, not on the server, and other kinds of link start apps.
    public static func link(_ raw: String) -> URL? {
        guard raw.count <= 8_192, let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty else { return nil }
        return url
    }
}

extension UpdateCheck {
    /// The "What's new" page of an update: only a page of this project on
    /// GitHub, whatever the feed says. Anything else gives the latest release.
    public static func notesPage(_ url: URL?) -> URL {
        guard let url, url.scheme?.lowercased() == "https", url.host?.lowercased() == "github.com",
              url.user == nil, url.port == nil, url.path.hasPrefix("/\(repository)/"), !url.path.contains("..") else { return latestURL }
        return url
    }
}
