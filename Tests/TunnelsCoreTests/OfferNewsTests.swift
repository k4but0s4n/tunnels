import XCTest
@testable import TunnelsCore

final class OfferNewsTests: XCTestCase {
    func testEachOfferIsToldOnce() {
        let web = ConnectService(name: "Web", host: "127.0.0.1", port: 8000)
        var c = ConnectFile.PairedComputer(id: UUID(), name: "omarchy", key: "k", fingerprint: "f", system: "Linux", pairedAt: Date(), services: [])
        var s = Incoming.Snapshot()
        s.computers = [c]
        var news = OfferNews()
        XCTAssertEqual(news.new(s), [])
        s.offers[c.id] = [web]
        XCTAssertEqual(news.new(s), [.init(computer: "omarchy", services: [web])])
        XCTAssertEqual(news.new(s), [])
        // Gone while disconnected, and back: not news.
        s.offers = [:]
        XCTAssertEqual(news.new(s), [])
        s.offers[c.id] = [web]
        XCTAssertEqual(news.new(s), [])
        // Refused, then forgotten as refused: asking again is news.
        c.refused = [web]
        s.computers = [c]
        XCTAssertEqual(news.new(s), [])
        c.refused = nil
        s.computers = [c]
        XCTAssertEqual(news.new(s).count, 1)
        XCTAssertEqual(Wording.offered(.init(computer: "omarchy", services: [web])).title, "omarchy wants to share Web")
    }
}
