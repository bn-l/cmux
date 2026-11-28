import SwiftUI

/// The keyboard / content-type behavior for an add-device text field.
enum AddDeviceInputKind {
    case text
    case url
    case number
    /// A pairing code: letters and digits, upper-case, no corrections.
    case code
}
