@testable import NoonPhoneKit
import XCTest

@MainActor final class PhoneLockTests: XCTestCase {
    private var stored = PhonePrivacy()
    private var attempts = 0
    private var pass = true
    private var inaccessible = false

    private func makeLock() -> PhoneLock {
        PhoneLock(load: {
            if self.inaccessible { throw CocoaError(.fileReadNoPermission) }
            return self.stored
        }, save: {
            if self.inaccessible { throw CocoaError(.fileWriteNoPermission) }
            self.stored = $0
        }) { _, _ in
            self.attempts += 1
            return self.pass
        }
    }

    func testOptInRequiresAuthenticationAndSurvivesRelaunch() async {
        let lock = makeLock()
        XCTAssertTrue(lock.locked)
        await lock.becameActive()
        XCTAssertFalse(lock.locked)
        XCTAssertEqual(attempts, 0)
        XCTAssertTrue(lock.setHideNames(true))
        pass = false
        await lock.setRequireUnlock(true)
        XCTAssertFalse(stored.requireUnlock)
        pass = true
        await lock.setRequireUnlock(true)
        XCTAssertTrue(stored.requireUnlock)
        XCTAssertTrue(stored.hideNames)
        let launched = makeLock()
        XCTAssertTrue(launched.locked)
        await launched.becameActive()
        XCTAssertFalse(launched.locked)
        XCTAssertEqual(attempts, 3)
        pass = false
        await launched.setRequireUnlock(false)
        XCTAssertTrue(stored.requireUnlock)
        pass = true
        await launched.setRequireUnlock(false)
        launched.enteredBackground()
        XCTAssertFalse(launched.locked)
        XCTAssertTrue(stored.hideNames)
    }

    func testCancelDoesNotLoopOrAllowSettingsChangesAndRetryWorks() async {
        stored.requireUnlock = true
        let lock = makeLock()
        pass = false
        await lock.becameActive()
        await lock.becameActive()
        XCTAssertTrue(lock.locked)
        XCTAssertFalse(lock.setHideNames(true))
        pass = true
        await lock.setRequireUnlock(false)
        XCTAssertEqual(attempts, 1)
        await lock.unlock()
        XCTAssertFalse(lock.locked)
        XCTAssertNil(lock.problem)
        lock.enteredBackground()
        XCTAssertTrue(lock.locked)
        await lock.becameActive()
        XCTAssertEqual(attempts, 3)
        XCTAssertFalse(lock.locked)
    }

    func testUnreadableSettingsStayLockedAndFailedSaveDoesNotChangePolicy() async {
        let lock = makeLock()
        inaccessible = true
        await lock.becameActive()
        XCTAssertTrue(lock.locked)
        XCTAssertNotNil(lock.problem)
        inaccessible = false
        await lock.unlock()
        XCTAssertFalse(lock.locked)
        inaccessible = true
        XCTAssertFalse(lock.setHideNames(true))
        await lock.setRequireUnlock(true)
        XCTAssertEqual(lock.settings, PhonePrivacy())
        XCTAssertNotNil(lock.problem)
    }

    func testBackgroundRevokesPendingResultEvenAfterAnotherPromptStarts() async {
        stored.requireUnlock = true
        var replies: [CheckedContinuation<Bool, Never>] = []
        let lock = PhoneLock(load: { self.stored }, save: { _ in XCTFail() }) { _, _ in
            await withCheckedContinuation { replies.append($0) }
        }
        let first = Task { await lock.becameActive() }
        while replies.isEmpty { await Task.yield() }
        lock.enteredBackground()
        let second = Task { await lock.becameActive() }
        while replies.count < 2 { await Task.yield() }
        replies[0].resume(returning: true)
        await first.value
        XCTAssertTrue(lock.locked)
        XCTAssertTrue(lock.busy)
        replies[1].resume(returning: true)
        await second.value
        XCTAssertFalse(lock.locked)
        XCTAssertFalse(lock.busy)
    }
}
