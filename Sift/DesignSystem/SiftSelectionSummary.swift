import SwiftUI

/// The left side of a cleanup footer: "12 of 604 selected, 3.1 GB of 13.3 GB".
/// The selected count and size carry the accent.
struct SiftSelectionSummary: View {
    let selectedCount: Int
    let totalCount: Int
    let selectedSize: Int64
    let totalSize: Int64

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            countLine
            Text(verbatim: ", ")
                .font(.sift(13.5, weight: 200))
                .foregroundStyle(SiftColor.textPrimary)
            Text(verbatim: SiftFormat.bytes(selectedSize))
                .font(.siftMono(13.5, weight: 700))
                .foregroundStyle(SiftColor.accent)
            Text(verbatim: " ")
                .font(.sift(13.5, weight: 200))
                .foregroundStyle(SiftColor.textPrimary)
            ofTotalSize
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    /// One localized sentence, so each language orders the two numbers its own
    /// way. The numbers keep their own weight inside the light sentence.
    private var countLine: Text {
        // `foregroundColor` is the variant that returns Text on macOS 13.
        let count = Text(verbatim: selectedCount.formatted())
            .font(.sift(13.5, weight: 700))
            .foregroundColor(SiftColor.accent)
        let total = Text(verbatim: totalCount.formatted())
            .font(.sift(13.5, weight: 700))
        return Text("\(count) of \(total) selected")
            .font(.sift(13.5, weight: 200))
            .foregroundColor(SiftColor.textPrimary)
    }

    /// One localized phrase, so each language orders "of" and the total size
    /// its own way. The size keeps weight 700 inside the light phrase.
    private var ofTotalSize: Text {
        // `foregroundColor` is the variant that returns Text on macOS 13.
        let total = Text(verbatim: SiftFormat.bytes(totalSize))
            .font(.siftMono(13.5, weight: 700))
            .foregroundColor(SiftColor.textPrimary)
        return Text("of \(total)")
            .font(.sift(13.5, weight: 200))
            .foregroundColor(SiftColor.textPrimary)
    }
}
