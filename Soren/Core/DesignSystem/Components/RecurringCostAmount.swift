import SwiftUI
import UIKit

/// A complete recurring-cost amount, measured with the same UIKit font used to draw it.
struct RecurringCostAmount: View {
    let value: String
    let font: UIFont
    /// Set only after the parent has selected its full-width arrangement.
    let fittingWidth: CGFloat?

    var body: some View {
        if let fittingWidth, fittingWidth > 0 {
            if let size = Self.fittingSize(of: value, font: font, width: fittingWidth) {
                amount(at: size)
            } else {
                ScrollView(.horizontal) {
                    amount(at: min(font.pointSize, 17))
                }
                .frame(maxWidth: fittingWidth, alignment: .leading)
            }
        } else {
            amount(at: font.pointSize)
        }
    }

    private func amount(at size: CGFloat) -> some View {
        Text(verbatim: value)
            .font(Font(font.withSize(size)))
            .fixedSize()
    }

    static func width(of value: String, font: UIFont) -> CGFloat {
        ceil((value as NSString).size(withAttributes: [.font: font]).width)
    }

    static func fittingSize(of value: String, font: UIFont, width: CGFloat) -> CGFloat? {
        if Self.width(of: value, font: font) <= width { return font.pointSize }

        var lower = min(font.pointSize, 17)
        guard Self.width(of: value, font: font.withSize(lower)) <= width else { return nil }

        var upper = font.pointSize
        while upper - lower > 0.125 {
            let size = (upper + lower) / 2
            if Self.width(of: value, font: font.withSize(size)) <= width {
                lower = size
            } else {
                upper = size
            }
        }
        return lower
    }
}
