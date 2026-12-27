// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import UIKit

/// Colour roles. Every role has a light, a dark and two Increase Contrast values in the asset catalog; views never name a colour value.
///
/// Rules that keep red unambiguous: the brand colour is a fill (the one main action) or a mark (progress, selection, the sentence being
/// read), never the text of a list action. System red appears only through `role: .destructive`.
enum Palette {
    /// Background of the one main action; its label is white.
    static let brandFill = Color("Palette/BrandFill")
    /// Marks on the page: progress, check marks, the margin line.
    static let brandInk = Color("Palette/BrandInk")
    /// Secondary text with 4.5:1 on every background; the system's own secondary colour has less.
    static let secondary = Color("Palette/TextSecondary")
    /// Quiet surface behind a control.
    static let tile = Color("Palette/Tile")
    static let success = Color("Palette/Success")
    static let warning = Color("Palette/Warning")

    enum UI {
        static let brandFill = UIColor(named: "Palette/BrandFill") ?? .systemRed
        static let tile = UIColor(named: "Palette/Tile") ?? .secondarySystemFill
        static let brandInk = UIColor(named: "Palette/BrandInk") ?? .systemRed
        static let textSecondary = UIColor(named: "Palette/TextSecondary") ?? .secondaryLabel
    }
}

/// Distances and sizes in points. Text and symbols use text styles, so there are no font sizes here.
enum Metrics {
    /// The margin iOS itself uses for the rows of lists: 16 pt, 20 pt on wide phones and iPad, and 20 pt everywhere before iOS 26. Everything
    /// else on a page keeps to it.
    static let margin: CGFloat = MainActor.assumeIsolated { if #available(iOS 26, *) { return UIScreen.main.bounds.width < 414 ? 16 : 20 } else { return 20 } }
    /// Width of the line that marks what is being read. It stands in the middle of the margin.
    static let mark: CGFloat = 3
    static let tight: CGFloat = 4, small: CGFloat = 8, medium: CGFloat = 12, large: CGFloat = 16, section: CGFloat = 28
    /// Smallest touch target.
    static let touch: CGFloat = 44
    /// Text columns stop growing here on wide screens.
    static let readable: CGFloat = 680
}
