import Foundation
@testable import UsageCore

final class HuntRangeTests: XCTestCase {
    private var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private func utcDate(_ year: Int, _ month: Int, _ day: Int, hour: Int = 0, minute: Int = 0) -> Date {
        var comps = DateComponents()
        comps.calendar = utcCalendar
        comps.timeZone = utcCalendar.timeZone
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        return comps.date!
    }

    func testInvertedCustomRangeSwapsEndpointsBeforeDayRounding() {
        let cal = utcCalendar
        let d10 = utcDate(2027, 1, 10, hour: 12)
        let d13 = utcDate(2027, 1, 13, hour: 12)
        let now = utcDate(2027, 1, 20, hour: 12)

        let normal = RangeSelection(preset: .custom, customStart: d10, customEnd: d13)
            .interval(now: now, calendar: cal)
        let inverted = RangeSelection(preset: .custom, customStart: d13, customEnd: d10)
            .interval(now: now, calendar: cal)

        let expected = DateInterval(start: utcDate(2027, 1, 10), end: utcDate(2027, 1, 14))
        XCTAssertEqual(normal, expected)
        XCTAssertEqual(inverted, expected)
        XCTAssertEqual(inverted, normal)
    }

    func testEqualCustomRangeKeepsSingleDayBehavior() {
        let cal = utcCalendar
        let d10 = utcDate(2027, 1, 10, hour: 9)
        let now = utcDate(2027, 1, 20, hour: 12)

        let interval = RangeSelection(preset: .custom, customStart: d10, customEnd: d10)
            .interval(now: now, calendar: cal)

        XCTAssertEqual(interval, DateInterval(start: utcDate(2027, 1, 10), end: utcDate(2027, 1, 11)))
    }

    func testInvertedCustomRangeStillClampsEndToNow() {
        let cal = utcCalendar
        let d10 = utcDate(2027, 1, 10, hour: 9)
        let d13 = utcDate(2027, 1, 13, hour: 15)
        let now = utcDate(2027, 1, 13, hour: 18)

        let interval = RangeSelection(preset: .custom, customStart: d13, customEnd: d10)
            .interval(now: now, calendar: cal)

        XCTAssertEqual(interval, DateInterval(start: utcDate(2027, 1, 10), end: now))
    }

    func testCursorRecoveryInstructionRendersPlainTextWithoutRunBacktick() {
        let instruction = "Paste a dashboard JWT into the bearer file (Settings path or default), or set CURSOR_ACCESS_TOKEN."

        let authExpired = HealthDisplay.recovery(for: .authExpired, presence: .active, instruction: instruction)
        let notLoggedIn = HealthDisplay.recovery(for: .ok, presence: .unavailable(.notLoggedIn), instruction: instruction)

        XCTAssertEqual(authExpired, .reLoginInstruction(instruction))
        XCTAssertEqual(notLoggedIn, .reLoginInstruction(instruction))
        XCTAssertEqual(authExpired.displayText, instruction)
        XCTAssertEqual(notLoggedIn.displayText, instruction)
        XCTAssertFalse((authExpired.displayText ?? "").contains("Run `"))
        XCTAssertFalse((notLoggedIn.displayText ?? "").contains("Run `"))

        let cliAction = HealthDisplay.recovery(for: .authExpired, presence: .active, cli: "grok")
        XCTAssertEqual(cliAction, .reLogin(cli: "grok"))
        XCTAssertEqual(cliAction.displayText, "Run `grok` once in a terminal to re-log in.")
    }
}
