import Foundation

/// How far a Modified date leans toward red, by the age of the file.
///
/// Up to a week old there is no tint. From there the tint grows in a straight
/// line and reaches its 80% ceiling at one year; older files stay at 80%, so
/// the date never loses the last of its own text color.
enum ModifiedDateTint {
    static let freshDays: Double = 7
    static let fullDays: Double = 365
    static let maximum: Double = 0.8

    /// The share of red, 0 to `maximum`, for a file `days` old.
    static func fraction(ageInDays days: Double) -> Double {
        guard days > freshDays else { return 0 }
        return min(1, (days - freshDays) / (fullDays - freshDays)) * maximum
    }

    /// The share of red for a modification date, counted in whole days.
    /// A missing date and a date in the future get no tint.
    static func fraction(modified: Date?, now: Date = Date()) -> Double {
        guard let modified else { return 0 }
        return fraction(ageInDays: (now.timeIntervalSince(modified) / 86_400).rounded(.down))
    }
}
