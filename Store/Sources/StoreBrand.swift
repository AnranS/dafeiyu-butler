import Foundation

/// Keep the shared scanner's translations in this sandbox. The desktop edition's
/// preference domains and Pomelo data migration do not belong in the Store app.
enum Brand {
    static let bundleID = Bundle.main.bundleIdentifier ?? "app.pomelo.cleaner.store"
    static let appBundle: Bundle? = Bundle.main
}
