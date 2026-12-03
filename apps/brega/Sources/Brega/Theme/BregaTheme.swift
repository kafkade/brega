import SwiftUI

/// Design tokens for the Brega iOS app.
///
/// Centralizes colors, spacing, and typography so views stay consistent.
enum BregaTheme {

    // MARK: - Colors
    //
    // Accessibility (N-08): colors are never the only way meaning is shown
    // (text, symbols, or shapes carry it too). System red and orange are
    // below WCAG AA (4.5:1) for small text on light backgrounds, so the
    // colors used for text (`destructive`, `warning`) are darker in light
    // mode and lighter in dark mode (≥ 5:1 on plain and grouped
    // backgrounds). The rest are for fills, icons, and tints.

    enum Colors {
        /// The app's tint: system blue is just under 4.5:1 as small text on
        /// white, so it's a little darker in light mode.
        static let accent = Color.adaptive(light: (0.0, 0.40, 0.85), dark: (0.25, 0.60, 1.0))
        static let destructive = Color.adaptive(light: (0.77, 0.08, 0.11), dark: (1.0, 0.42, 0.40))
        static let success = Color.green
        static let warning = Color.adaptive(light: (0.70, 0.31, 0.0), dark: (1.0, 0.65, 0.30))

        static let priorityHigh = Color.red
        static let priorityMedium = Color.orange
        static let priorityLow = Color.blue

        static let habitBuild = Color.green
        static let habitBreak = Color.purple

        static let timerActive = Color.green
        static let timerPaused = Color.orange

        static let focusWork = Color.red
        static let focusBreak = Color.green
    }

    // MARK: - Spacing

    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    // MARK: - Corner radius

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 10
        static let lg: CGFloat = 16
        static let full: CGFloat = 999
    }
}

extension Color {
    /// A color with separate sRGB values for light and dark appearance.
    static func adaptive(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
        #else
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
        })
        #endif
    }
}
