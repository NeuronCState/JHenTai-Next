import XCTest
@testable import JHenTaiNativeUI

final class ReaderSpeechRequestGateTests: XCTestCase {
    func testAcceptsOnlyTheSameSessionAndPage() {
        var gate = ReaderSpeechRequestGate()
        let ticket = gate.begin(sessionId: "a", pageIndex: 2)

        XCTAssertTrue(gate.accepts(ticket, sessionId: "a", pageIndex: 2))
        XCTAssertFalse(gate.accepts(ticket, sessionId: "a", pageIndex: 3))
        XCTAssertFalse(gate.accepts(ticket, sessionId: "b", pageIndex: 2))
    }

    func testStaleRequestCannotFinishANewerOne() {
        var gate = ReaderSpeechRequestGate()
        let old = gate.begin(sessionId: "a", pageIndex: 1)
        let new = gate.begin(sessionId: "a", pageIndex: 1)

        XCTAssertFalse(gate.accepts(old, sessionId: "a", pageIndex: 1))
        XCTAssertFalse(gate.finish(old))
        XCTAssertTrue(gate.hasPendingRequest)
        XCTAssertTrue(gate.finish(new))
        XCTAssertFalse(gate.hasPendingRequest)
    }

    func testInvalidateDropsInFlightRequest() {
        var gate = ReaderSpeechRequestGate()
        let ticket = gate.begin(sessionId: "a", pageIndex: 1)
        gate.invalidate()

        XCTAssertFalse(gate.hasPendingRequest)
        XCTAssertFalse(gate.accepts(ticket, sessionId: "a", pageIndex: 1))
        XCTAssertFalse(gate.finish(ticket))
    }
}
