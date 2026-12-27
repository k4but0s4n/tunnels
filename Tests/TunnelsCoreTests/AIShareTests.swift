import XCTest
@testable import TunnelsCore

/// A shared link from a sentence, and "Explain this" for one request to it.
final class AIShareTests: XCTestCase {
    let vite = LocalServer(port: 5173, pid: 9, program: "node", command: "node /Users/sam/secret-project/node_modules/.bin/vite", directory: "/Users/sam/secret-project")
    let times: [TimeInterval] = [3600, 8 * 3600, 86400]
    func read(_ o: [String: Any], _ sentence: String, servers: [String] = ["web-1"]) throws -> AIShareDraft {
        var all: [String: Any] = ["port": 0, "through": "", "server": "", "password": false, "minutes": 0]
        all.merge(o) { $1 }
        return try AIShare.read(FakeWeb.json(all), sentence, running: [vite], servers: servers, times: times)
    }

    func testTheSentenceInTheMockup() throws {
        let d = try read(["port": 5173, "password": true, "minutes": 480], "my Vite dev server for 8 hours, with a password")
        XCTAssertEqual(d.port, 5173)
        XCTAssertNil(d.relay)
        XCTAssertTrue(d.password)
        XCTAssertEqual(d.stops, .after(8 * 3600))
        XCTAssertEqual(d.filled, [.port, .password, .stops])
        XCTAssertEqual(d.understood.count, 3)
        XCTAssertEqual(d.choose, [Wording.AI.chooseThroughWhat])
        XCTAssertTrue(Wording.AI.plainShare(port: 5173, password: true, stops: 8 * 3600).contains("for the next 8 hours."))
        XCTAssertTrue(Wording.AI.plainShare(port: 1, password: false, stops: 3600).contains("for the next hour."))
    }

    func testOnlyTheSentenceAndNamesAreSent() {
        let t = AIShare.question("share vite\nwith password=hunter22", running: [vite]).messages[0].text
        XCTAssertTrue(t.contains("vite on port 5173"), t)
        for w in ["secret-project", "sam", "hunter22"] { XCTAssertFalse(t.contains(w), t) }
    }

    func testNothingIsMadeUp() throws {
        // A port that nobody wrote and nothing answers on.
        XCTAssertNil(try read(["port": 8080], "my web app").port)
        XCTAssertEqual(try read(["port": 8080], "port 8080").port, 8080)
        // A server that isn't in the form, or not in the sentence.
        XCTAssertNil(try read(["through": "server", "server": "web-9"], "port 8080 through web-9").server)
        XCTAssertNil(try read(["through": "server", "server": "web-1"], "port 8080").server)
        XCTAssertEqual(try read(["through": "server", "server": "web-1"], "port 8080 through web-1").server, "web-1")
        // The relay only on the person's own word.
        XCTAssertNil(try read(["through": "relay"], "port 8080").relay)
        XCTAssertEqual(try read(["through": "relay"], "port 8080 with the free relay").relay, true)
        XCTAssertThrowsError(try AIShare.read("no", "x", running: [], servers: [], times: times))
    }

    func testNeverLongerThanAsked() throws {
        let d = try read(["minutes": 180], "3 hours")
        XCTAssertEqual(d.stops, .after(3600))
        XCTAssertTrue(d.choose.contains { $0.contains("3 hours") })
        XCTAssertEqual(try read(["minutes": -1], "until I stop it").stops, .never)
        XCTAssertNil(try read([:], "x").stops)
        XCTAssertEqual(try read(["minutes": Int.max], "x").stops, .after(86400))
    }

    // MARK: One request

    func exchange(_ body: String, type: String = "application/json", path: String = "/hooks/orders", status: Int = 500, response: String = #"{"at":"orders.js:41","error":"TypeError: Cannot read properties of undefined (reading 'city')"}"#) -> ShareInspector.Exchange {
        .init(time: Date(), method: "POST", path: path,
              requestHeaders: [.init("Content-Type", type), .init("Cookie", "sid=c00kie"), .init("Authorization", "Bearer abcdefgh12345"), .init("X-Signature", "s1gnature"), .init("X-Forwarded-For", "203.0.113.9")],
              requestBody: Data(body.utf8), status: status, responseHeaders: [.init("Set-Cookie", "sid=other")], responseBody: Data(response.utf8), duration: 0.038)
    }
    let share = Tunnel(name: "Web app", host: "web-1.example.com", user: "ops", keyPath: "/home/sam/.ssh/id", forwards: [])
    func text(_ e: ShareInspector.Exchange) -> String { AIReport(e, share: share).text }

    func testValuesNeverLeave() {
        let t = text(exchange(#"{"customer":{"name":"Ada Example","vip":true},"id":8842,"total":49.90,"tags":["a@example.com","b"],"none":null,"5551234567":"x"}"#,
                              path: "/orders/8841/ada@example.com/Zk3x9QpLm2Wv8Rt/v2/list.json?email=ada@example.com&page=2&8f3a9c1d2e=1"))
        for w in ["Ada", "8842", "49.9", "example.com", "8841", "Zk3x9", "c00kie", "abcdefgh", "s1gnature", "203.0.113.9", "sid=", "8f3a9c", "5551234567", "Web app", "web-1", "ops"] { XCTAssertFalse(t.contains(w), w + " in\n" + t) }
        XCTAssertTrue(t.contains(#"{ text: text, "customer": { "name": text, "vip": true or false }, "id": number, "none": null, "tags": [ text, … 2 in all ], "total": number }"#), t)
        XCTAssertTrue(t.contains("POST /orders/number/text/text/v2/list.json?email=text&page=number&text  →  500, after 38 ms"), t)
        XCTAssertTrue(t.contains("orders.js:41"), t)
    }

    func testOtherBodies() {
        XCTAssertTrue(text(exchange("name=Ada&age=36", type: "application/x-www-form-urlencoded; charset=utf-8")).contains("name=text&age=number"))
        let t = text(exchange("Ada was here", type: "multipart/form-data; boundary=ada"))
        XCTAssertTrue(t.contains("text, 12 bytes"), t)
        XCTAssertFalse(t.contains("oundary"), t)
        XCTAssertTrue(text(exchange("", status: 0, response: "")).contains("no answer"))
        XCTAssertFalse(text(exchange("{}", response: "password=hunter22 failed")).contains("hunter22"))
    }

    func testOnlyTheTwoButtons() throws {
        let raw = FakeWeb.json(["title": "This order has no address", "cause": "Line 41 reads `city` from **customer.address**.", "evidence": "Cannot read properties of undefined (reading 'city')",
                                "steps": ["none", "replay", "resend", "command", "reconnect"].map { ["text": "Do it.", "button": $0, "command": "rm -rf /"] }])
        let r = AIReport(exchange("{}"), share: share), a = try AIAnswer.read(raw, report: r)
        XCTAssertEqual(a.steps.map(\.action), [nil, .replay, .resend, nil, nil])
        XCTAssertEqual(a.cause, "Line 41 reads city from customer.address.")
        XCTAssertTrue(a.steps.allSatisfy { $0.command == nil })
        XCTAssertTrue(a.evidence?.contains("reading 'city'") == true)
        XCTAssertTrue(AIExplain(r).question().instructions.contains("replay"))
    }

    func testWhichRequestsHaveIt() {
        XCTAssertTrue(AIReport.hasProblem(500, refused: false))
        XCTAssertTrue(AIReport.hasProblem(0, refused: false))
        XCTAssertFalse(AIReport.hasProblem(200, refused: false))
        XCTAssertFalse(AIReport.hasProblem(401, refused: true))
    }
}
