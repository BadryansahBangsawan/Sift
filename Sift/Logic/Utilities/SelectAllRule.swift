import Foundation

/// What a select-all checkbox shows for the rows it covers.
enum SelectAllState: Equatable {
    /// No row is selected: the box is empty.
    case none
    /// Some rows are selected, but not all: the box shows a dash.
    case some
    /// Every row is selected: the box is checked.
    case all
}

/// The select-all checkbox above a cleanup list.
///
/// A click selects every row only when nothing is selected. With any row
/// selected, checked or mixed, a click clears them all, so one click always
/// gets back to an empty selection.
enum SelectAllRule {
    static func state(selected: Int, total: Int) -> SelectAllState {
        guard total > 0, selected > 0 else { return .none }
        return selected >= total ? .all : .some
    }

    /// True when a click selects every row, false when it deselects them.
    static func selectsOnClick(_ state: SelectAllState) -> Bool {
        state == .none
    }
}
