import CoreGraphics

// Sizes shared with window.m, which draws the navigation bar and traffic lights inside the phone window.
enum NavBar {
    static let height: CGFloat = 44
    static let gap: CGFloat = 6
    static let lights: CGFloat = 34 // room above the phone for the floating traffic lights
    static let corner: CGFloat = 16 // matches the phone window
}
