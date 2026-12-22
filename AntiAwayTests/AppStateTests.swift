import AppKit
import Combine
import XCTest
@testable import AntiAway

final class AppStateTests: XCTestCase {
    @MainActor
    func testTurningSwitchOffBlocksAnAlreadyQueuedTimerCallback() {
        let defaults = makeDefaults()
        let recorder = ActivityRecorder(hasPermission: true)
        let state = AppState(defaults: defaults, simulator: recorder)

        state.setEnabled(true)
        XCTAssertTrue(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 1, "Enabling posts the initial activity signal")

        state.handleActivityTimerFired()
        XCTAssertEqual(recorder.postCount, 2, "An active timer callback posts a signal")

        state.setEnabled(false)
        state.handleActivityTimerFired()

        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(defaults.bool(forKey: "isEnabled"))
        XCTAssertEqual(recorder.postCount, 2, "No signal is posted after the switch is off")
    }

    @MainActor
    func testTurningSwitchOffCancelsDeferredEnableAfterPermissionGrant() {
        let defaults = makeDefaults()
        let recorder = ActivityRecorder(hasPermission: false)
        let state = AppState(defaults: defaults, simulator: recorder)

        state.setEnabled(true)
        XCTAssertFalse(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 0)

        state.setEnabled(false)
        recorder.hasPermission = true
        state.refreshPermission()

        XCTAssertFalse(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 0, "Granting permission later must not reactivate an app the user switched off")
    }

    @MainActor
    func testPermissionGrantClearsWarningAndStartsActivityOnce() {
        let recorder = ActivityRecorder(hasPermission: false)
        let state = AppState(defaults: makeDefaults(), simulator: recorder)
        state.setEnabled(true)
        XCTAssertNotNil(state.errorMessage)

        recorder.hasPermission = true
        state.refreshPermission()
        state.refreshPermission()

        XCTAssertNil(state.errorMessage)
        XCTAssertTrue(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 1)
        state.setEnabled(false)
    }

    @MainActor
    func testRestoringRevokedPermissionClearsTimerError() {
        let recorder = ActivityRecorder(hasPermission: true)
        let state = AppState(defaults: makeDefaults(), simulator: recorder)
        state.setEnabled(true)
        recorder.hasPermission = false
        state.handleActivityTimerFired()
        XCTAssertFalse(state.isEnabled)
        XCTAssertNotNil(state.errorMessage)

        recorder.hasPermission = true
        state.refreshPermission()

        XCTAssertTrue(state.isEnabled)
        XCTAssertNil(state.errorMessage)
        XCTAssertEqual(recorder.postCount, 2)
        state.setEnabled(false)
    }

    @MainActor
    func testPermissionRefreshPreservesEventCreationError() {
        let recorder = ActivityRecorder(hasPermission: true)
        recorder.postError = .eventCreationFailed
        let state = AppState(defaults: makeDefaults(), simulator: recorder)
        state.setEnabled(true)
        recorder.postError = nil
        state.refreshPermission()

        XCTAssertEqual(state.errorMessage, ActivitySimulationError.eventCreationFailed.localizedDescription)
        state.setEnabled(false)
    }

    @MainActor
    func testQueuedTimerAtScheduleEndStopsBeforeBoundaryCallback() {
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduler = ScheduleBoundarySchedulerSpy()
        let day = Date.now
        var now = date(on: day, hour: 16, minute: 59)
        let state = AppState(defaults: makeDefaults(), simulator: recorder, nowProvider: { now },
                             scheduleBoundaryScheduler: scheduler)
        state.setScheduleEnabled(true)
        XCTAssertEqual(recorder.postCount, 1)

        now = date(on: day, hour: 17)
        state.handleActivityTimerFired()

        XCTAssertEqual(recorder.postCount, 1)
        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(state.isScheduledNow)
        XCTAssertGreaterThan(scheduler.scheduledDelay ?? 0, 60 * 60)
    }

    @MainActor
    func testLatePermissionGrantCannotStartActivityOutsideOvernightSchedule() {
        let recorder = ActivityRecorder(hasPermission: false)
        let day = Date.now
        var now = date(on: day, hour: 5, minute: 59)
        let state = AppState(defaults: makeDefaults(), simulator: recorder, nowProvider: { now },
                             scheduleBoundaryScheduler: ScheduleBoundarySchedulerSpy())
        state.setScheduleStartTime(date(on: day, hour: 22))
        state.setScheduleEndTime(date(on: day, hour: 6))
        state.setScheduleEnabled(true)
        XCTAssertTrue(state.isScheduledNow)

        now = date(on: day, hour: 6)
        recorder.hasPermission = true
        state.refreshPermission()

        XCTAssertEqual(recorder.postCount, 0)
        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(state.isScheduledNow)
        XCTAssertNil(state.errorMessage)
    }

    @MainActor
    func testDailyScheduleStartsAndStopsActivity() {
        let defaults = makeDefaults()
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduledDay = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: .now)!
        let tenAM = date(on: scheduledDay, hour: 10)
        let state = AppState(defaults: defaults, simulator: recorder, nowProvider: { tenAM })

        state.setScheduleStartTime(date(on: scheduledDay, hour: 9))
        state.setScheduleEndTime(date(on: scheduledDay, hour: 17))
        state.setScheduleEnabled(true)

        XCTAssertTrue(state.scheduleEnabled)
        XCTAssertTrue(state.isScheduledNow)
        XCTAssertTrue(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 1)
        XCTAssertTrue(defaults.bool(forKey: "scheduleEnabled"))

        state.refreshSchedule(at: date(on: scheduledDay, hour: 18))
        state.handleActivityTimerFired()

        XCTAssertFalse(state.isScheduledNow)
        XCTAssertFalse(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 1, "No activity may be posted after the scheduled end")
    }

    @MainActor
    func testScheduleBoundaryStartsAndStopsWithoutOpeningMenu() {
        let defaults = makeDefaults()
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduler = ScheduleBoundarySchedulerSpy()
        let scheduledDay = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: .now)!
        var now = date(on: scheduledDay, hour: 8)
        let state = AppState(
            defaults: defaults,
            simulator: recorder,
            nowProvider: { now },
            scheduleBoundaryScheduler: scheduler
        )

        state.setScheduleStartTime(date(on: scheduledDay, hour: 9))
        state.setScheduleEndTime(date(on: scheduledDay, hour: 17))
        state.setScheduleEnabled(true)

        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(state.isScheduledNow)
        XCTAssertEqual(scheduler.scheduledDelay ?? 0, 60 * 60 + 0.5, accuracy: 1)

        now = date(on: scheduledDay, hour: 9, minute: 1)
        scheduler.fire()

        XCTAssertTrue(state.isEnabled)
        XCTAssertTrue(state.isScheduledNow)
        XCTAssertEqual(recorder.postCount, 1)
        XCTAssertNotNil(scheduler.scheduledAction, "The end boundary must be scheduled immediately")

        now = date(on: scheduledDay, hour: 17, minute: 1)
        scheduler.fire()

        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(state.isScheduledNow)
        XCTAssertEqual(recorder.postCount, 1, "Stopping at the boundary must not post another signal")
        XCTAssertNotNil(scheduler.scheduledAction, "The next day's start must be scheduled")
    }

    @MainActor
    func testBackgroundDayChangeStopsActivityAtMidnight() async {
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduler = ScheduleBoundarySchedulerSpy()
        let day = Date.now
        var now = date(on: day, hour: 23, minute: 59)
        let state = AppState(
            defaults: makeDefaults(),
            simulator: recorder,
            nowProvider: { now },
            scheduleBoundaryScheduler: scheduler
        )
        state.setScheduleEndTime(date(on: day, hour: 0))
        state.setScheduleEnabled(true)
        XCTAssertTrue(state.isEnabled)

        now = Calendar.autoupdatingCurrent.date(byAdding: .minute, value: 1, to: now)!
        let stopped = expectation(description: "Day change stops activity at midnight")
        let observation = state.$isEnabled.first(where: { !$0 }).sink { _ in stopped.fulfill() }
        await Task.detached {
            dispatchPrecondition(condition: .notOnQueue(.main))
            NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        }.value
        await fulfillment(of: [stopped], timeout: 2)
        observation.cancel()

        XCTAssertFalse(state.isScheduledNow)
        XCTAssertEqual(recorder.postCount, 1)
        XCTAssertNotNil(scheduler.scheduledAction)
    }

    @MainActor
    func testWakeAtNineAfterSleepingSinceOneStartsActivityWithoutOpeningMenu() async {
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduler = ScheduleBoundarySchedulerSpy()
        let day = Date.now
        var now = date(on: day, hour: 1)
        let state = AppState(
            defaults: makeDefaults(),
            simulator: recorder,
            nowProvider: { now },
            scheduleBoundaryScheduler: scheduler
        )
        state.setScheduleEndTime(date(on: day, hour: 17, minute: 30))
        state.setScheduleEnabled(true)
        XCTAssertFalse(state.isEnabled)
        XCTAssertEqual(recorder.postCount, 0)

        now = date(on: day, hour: 9)
        let started = expectation(description: "Wake starts the scheduled window")
        let observation = state.$isEnabled.first(where: { $0 }).sink { _ in started.fulfill() }
        let center = NSWorkspace.shared.notificationCenter
        let wake = NSWorkspace.didWakeNotification
        await Task.detached {
            center.post(name: wake, object: nil)
        }.value
        await fulfillment(of: [started], timeout: 2)
        observation.cancel()

        XCTAssertTrue(state.isScheduledNow)
        XCTAssertEqual(recorder.postCount, 1)
        XCTAssertEqual(state.lastActivityDate, now)
        let end = date(on: day, hour: 17, minute: 30)
        XCTAssertEqual(scheduler.scheduledDelay ?? 0, end.timeIntervalSince(now) + 0.5, accuracy: 1)
        state.setScheduleEnabled(false)
    }

    @MainActor
    func testSystemClockChangeReevaluatesScheduleWithoutOpeningMenu() async {
        await checkScheduleChange(on: .NSSystemClockDidChange)
    }

    @MainActor
    func testSystemTimeZoneChangeReevaluatesScheduleWithoutOpeningMenu() async {
        await checkScheduleChange(on: .NSSystemTimeZoneDidChange)
    }

    @MainActor
    private func checkScheduleChange(on notification: Notification.Name) async {
        let defaults = makeDefaults()
        let recorder = ActivityRecorder(hasPermission: true)
        let scheduler = ScheduleBoundarySchedulerSpy()
        let scheduledDay = Calendar.autoupdatingCurrent.date(byAdding: .day, value: 1, to: .now)!
        var now = date(on: scheduledDay, hour: 10)
        let state = AppState(
            defaults: defaults,
            simulator: recorder,
            nowProvider: { now },
            scheduleBoundaryScheduler: scheduler
        )

        state.setScheduleStartTime(date(on: scheduledDay, hour: 9))
        state.setScheduleEndTime(date(on: scheduledDay, hour: 17))
        state.setScheduleEnabled(true)
        XCTAssertTrue(state.isEnabled)

        now = date(on: scheduledDay, hour: 18)
        let stopped = expectation(description: "Schedule stops on \(notification.rawValue)")
        let observation = state.$isEnabled.first(where: { !$0 }).sink { _ in stopped.fulfill() }
        NotificationCenter.default.post(name: notification, object: nil)
        await fulfillment(of: [stopped], timeout: 1)
        observation.cancel()

        XCTAssertFalse(state.isEnabled)
        XCTAssertFalse(state.isScheduledNow)
    }

    private func date(on day: Date, hour: Int, minute: Int = 0) -> Date {
        Calendar.autoupdatingCurrent.date(
            bySettingHour: hour,
            minute: minute,
            second: 0,
            of: day
        )!
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "AppStateTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}

final class DailyScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testDaytimeWindow() {
        let schedule = DailySchedule(startMinutes: 9 * 60, endMinutes: 17 * 60)

        XCTAssertTrue(schedule.contains(date(hour: 9), calendar: calendar))
        XCTAssertTrue(schedule.contains(date(hour: 16, minute: 59), calendar: calendar))
        XCTAssertFalse(schedule.contains(date(hour: 17), calendar: calendar))
        XCTAssertFalse(schedule.contains(date(hour: 8, minute: 59), calendar: calendar))
    }

    func testOvernightWindow() {
        let schedule = DailySchedule(startMinutes: 22 * 60, endMinutes: 6 * 60)

        XCTAssertTrue(schedule.contains(date(hour: 23), calendar: calendar))
        XCTAssertTrue(schedule.contains(date(hour: 5, minute: 59), calendar: calendar))
        XCTAssertFalse(schedule.contains(date(hour: 6), calendar: calendar))
        XCTAssertFalse(schedule.contains(date(hour: 12), calendar: calendar))
    }

    func testEqualTimesMeanAllDay() {
        let schedule = DailySchedule(startMinutes: 8 * 60, endMinutes: 8 * 60)

        XCTAssertTrue(schedule.contains(date(hour: 0), calendar: calendar))
        XCTAssertTrue(schedule.contains(date(hour: 23, minute: 59), calendar: calendar))
        XCTAssertNil(schedule.nextBoundary(after: date(hour: 12), calendar: calendar))
    }

    private func date(hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(
            year: 2026,
            month: 1,
            day: 15,
            hour: hour,
            minute: minute
        ))!
    }
}

final class SettingsWindowTests: XCTestCase {
    @MainActor
    func testSettingsFloatsAcrossSpacesAndYieldsToUpdates() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 560),
            styleMask: [.titled, .closable], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let anchor = SettingsWindowConfiguration.WindowAnchor()
        window.contentView = anchor

        XCTAssertEqual(window.level, .floating)
        XCTAssertFalse(window.hidesOnDeactivate)
        // SwiftUI can apply its default Settings behavior after the first layout.
        window.collectionBehavior = [.auxiliary, .fullScreenNone]
        NotificationCenter.default.post(name: NSWindow.didUpdateNotification, object: window)
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(window.collectionBehavior.contains(.canJoinAllApplications))
        XCTAssertTrue(window.collectionBehavior.contains(.fullScreenAuxiliary))

        anchor.isUpdating = true
        XCTAssertEqual(window.level, .normal)
        anchor.isUpdating = false
        XCTAssertEqual(window.level, .floating)
    }
}

final class UpdateConfigurationTests: XCTestCase {
    func testBundledUpdateConfigurationUsesHTTPSAndSignedArchives() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)
        let feedValue = try XCTUnwrap(info["SUFeedURL"] as? String)
        let feedURL = try XCTUnwrap(URL(string: feedValue))
        let publicKey = try XCTUnwrap(info["SUPublicEDKey"] as? String)

        XCTAssertEqual(feedURL.scheme, "https")
        XCTAssertFalse(publicKey.isEmpty)
        XCTAssertEqual(info["SUVerifyUpdateBeforeExtraction"] as? Bool, true)
        XCTAssertEqual(info["SUEnableSystemProfiling"] as? Bool, false)
    }
}

private final class ActivityRecorder: @unchecked Sendable, ActivityPosting {
    var hasPermission: Bool
    var postError: ActivitySimulationError?
    private(set) var postCount = 0

    init(hasPermission: Bool) {
        self.hasPermission = hasPermission
    }

    func hasAccessibilityPermission() -> Bool {
        hasPermission
    }

    func requestAccessibilityPermission() -> Bool {
        hasPermission
    }

    func postActivity() throws {
        guard hasPermission else { throw ActivitySimulationError.accessibilityDenied }
        if let postError { throw postError }
        postCount += 1
    }
}

@MainActor
private final class ScheduleBoundarySchedulerSpy: ScheduleBoundaryScheduling {
    private(set) var scheduledDelay: TimeInterval?
    private(set) var scheduledAction: (@MainActor @Sendable () -> Void)?

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        scheduledDelay = delay
        scheduledAction = action
    }

    func cancel() {
        scheduledDelay = nil
        scheduledAction = nil
    }

    func fire() {
        let action = scheduledAction
        scheduledAction = nil
        action?()
    }
}
