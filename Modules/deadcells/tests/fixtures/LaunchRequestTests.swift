import XCTest
final class FixtureContracts: XCTestCase {
    func testLaunchGate() {

        var request = DeadCellsLaunchRequest.idle
        var requests = 0

        func click(gamePresent: Bool = false) {
            if !gamePresent && request.begin() { requests += 1 }
        }

        click()
        click() // In-flight duplicate.
        XCTAssertTrue(requests == 1 && request.isSending)
        request.finish(success: true, applicationPresent: false)
        click() // Steam acknowledged the open, but the game is not visible yet.
        XCTAssertTrue(requests == 1 && request.isAwaitingApplication)
        request.requestInterrupted() // Replacing the backend doesn't undo a successful open.
        click()
        XCTAssertTrue(requests == 1)

        request.stopWaiting() // Deadline expired without a game.
        click()
        request.finish(success: false, applicationPresent: false)
        click() // A refused open can be retried immediately.
        XCTAssertTrue(requests == 3 && request.isSending)
        request.finish(success: true, applicationPresent: false)
        request.observeApplication() // macOS notified that the game appeared.
        click(gamePresent: true)
        XCTAssertTrue(requests == 3 && !request.isAwaitingApplication)
        click() // App closes; this is a new launch.
        XCTAssertTrue(requests == 4 && request.isSending)
        request.finish(success: true, applicationPresent: true)
        XCTAssertTrue(!request.isAwaitingApplication)

        click()
        request.observeApplication() // The game appeared before Steam's acknowledgement.
        request.observeApplication() // Repeated presence doesn't retire the in-flight request.
        click() // The game is no longer visible, but the original send is still in flight.
        XCTAssertTrue(requests == 5 && request.isSending)
        request.finish(success: true, applicationPresent: false)
        XCTAssertTrue(!request.isSending && !request.isAwaitingApplication)
        click() // Already observed: no added timer delay before a genuine retry.
        XCTAssertTrue(requests == 6 && request.isSending)
        request.observeApplication()
        request.requestInterrupted()
        XCTAssertTrue(!request.isSending && !request.isAwaitingApplication)
        request.finish(success: true, applicationPresent: false) // Retired completion before a new request.
        XCTAssertTrue(!request.isAwaitingApplication)
    }
}
