import LocalAuthentication

/// Lightweight wrapper around LAContext for checking biometric availability.
///
/// This service only checks device capabilities — the biometric prompt comes
/// from reading the vault key's Keychain item (`VaultKeyStore`), which is the
/// security boundary.
enum BiometricService {

    /// The type of biometric authentication available on this device.
    enum BiometricType: Sendable {
        case faceID
        case touchID
        case none

        /// User-facing label for the biometric type.
        var label: String {
            switch self {
            case .faceID: "Face ID"
            case .touchID: "Touch ID"
            case .none: "Biometrics"
            }
        }

        /// SF Symbol name for the biometric type.
        var systemImage: String {
            switch self {
            case .faceID: "faceid"
            case .touchID: "touchid"
            case .none: "lock.shield"
            }
        }
    }

    /// Whether biometric authentication is available on this device.
    ///
    /// Returns `false` if biometrics are not enrolled, hardware is unavailable,
    /// or the device passcode is not set.
    static func isAvailable() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    }

    /// The biometric hardware present, whether or not it is set up.
    static func hardwareType() -> BiometricType {
        let context = LAContext()
        var error: NSError?
        // `biometryType` is only populated after this call, even if it fails.
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
        switch context.biometryType {
        case .faceID: return .faceID
        case .touchID: return .touchID
        default: return .none
        }
    }

    /// The type of biometric hardware available.
    static func currentType() -> BiometricType {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
            return .none
        }
        switch context.biometryType {
        case .faceID:
            return .faceID
        case .touchID:
            return .touchID
        case .opticID:
            return .none
        @unknown default:
            return .none
        }
    }
}
