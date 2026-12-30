import Foundation

/// JSON that another computer or program wrote. Foundation's decoder stops the
/// whole app at a name with a broken letter in it, so all of it is read once
/// the plain way first, which only says no.
enum OthersJSON {
    static func decode<T: Decodable>(_ type: T.Type, from d: Data) -> T? {
        guard (try? JSONSerialization.jsonObject(with: d)) != nil else { return nil }
        return try? JSONDecoder().decode(type, from: d)
    }
}
