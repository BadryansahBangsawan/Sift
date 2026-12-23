import XCTest
@testable import Sift

/// The Modified column reddens with age: nothing for the first week, then a
/// straight line up to 80% red at one year, where it stays.
final class ModifiedDateTintTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func date(daysAgo days: Double) -> Date {
        now.addingTimeInterval(-days * 86_400)
    }

    func testAWeekOrNewerHasNoTint() {
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 0), 0)
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 7), 0)
    }

    func testTheTintStartsAfterDaySeven() {
        XCTAssertGreaterThan(ModifiedDateTint.fraction(ageInDays: 8), 0)
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 8), 0.8 / 358, accuracy: 1e-9)
    }

    func testOneYearReachesEightyPercent() {
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 365), 0.8, accuracy: 1e-9)
    }

    func testOlderThanAYearStaysAtEightyPercent() {
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 366), 0.8, accuracy: 1e-9)
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 4_000), 0.8, accuracy: 1e-9)
    }

    func testTheMidpointIsHalfTheCeiling() {
        // Day 186 is halfway between day 7 and day 365.
        XCTAssertEqual(ModifiedDateTint.fraction(ageInDays: 186), 0.4, accuracy: 1e-9)
    }

    func testTheTintNeverFalls() {
        var previous = 0.0
        for day in 0...400 {
            let fraction = ModifiedDateTint.fraction(ageInDays: Double(day))
            XCTAssertGreaterThanOrEqual(fraction, previous)
            previous = fraction
        }
    }

    func testDatesAreCountedInWholeDays() {
        XCTAssertEqual(ModifiedDateTint.fraction(modified: date(daysAgo: 7.9), now: now), 0)
        XCTAssertEqual(ModifiedDateTint.fraction(modified: date(daysAgo: 186), now: now), 0.4, accuracy: 1e-9)
        XCTAssertEqual(ModifiedDateTint.fraction(modified: date(daysAgo: 365), now: now), 0.8, accuracy: 1e-9)
        XCTAssertEqual(ModifiedDateTint.fraction(modified: date(daysAgo: 900), now: now), 0.8, accuracy: 1e-9)
    }

    func testAMissingOrFutureDateHasNoTint() {
        XCTAssertEqual(ModifiedDateTint.fraction(modified: nil, now: now), 0)
        XCTAssertEqual(ModifiedDateTint.fraction(modified: date(daysAgo: -30), now: now), 0)
    }
}
