import XCTest
@testable import Sift

/// The select-all checkbox above a cleanup list replaced the footer's
/// "Select all N" button. It shows three states and a click from any selected
/// state clears the rows.
final class SelectAllRuleTests: XCTestCase {
    func testNoSelectionIsUnchecked() {
        XCTAssertEqual(SelectAllRule.state(selected: 0, total: 12), .none)
    }

    func testEveryRowSelectedIsChecked() {
        XCTAssertEqual(SelectAllRule.state(selected: 12, total: 12), .all)
        XCTAssertEqual(SelectAllRule.state(selected: 1, total: 1), .all)
    }

    func testAPartialSelectionIsMixed() {
        XCTAssertEqual(SelectAllRule.state(selected: 1, total: 12), .some)
        XCTAssertEqual(SelectAllRule.state(selected: 11, total: 12), .some)
    }

    /// With no rows, "all of them" must not read as checked.
    func testAnEmptyListIsUnchecked() {
        XCTAssertEqual(SelectAllRule.state(selected: 0, total: 0), .none)
    }

    func testAClickWithNothingSelectedSelectsAll() {
        XCTAssertTrue(SelectAllRule.selectsOnClick(.none))
    }

    func testAClickWithAnySelectionDeselectsAll() {
        XCTAssertFalse(SelectAllRule.selectsOnClick(.some))
        XCTAssertFalse(SelectAllRule.selectsOnClick(.all))
    }

    /// A mixed box clears on the first click and fills on the second.
    func testClickingAMixedBoxClearsThenSelectsAll() {
        var selected = 5
        var seen: [Int] = []
        for _ in 0..<2 {
            let state = SelectAllRule.state(selected: selected, total: 12)
            selected = SelectAllRule.selectsOnClick(state) ? 12 : 0
            seen.append(selected)
        }
        XCTAssertEqual(seen, [0, 12])
    }
}
