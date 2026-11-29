import Foundation

/// Checks that the user wrote the recovery code down by asking for its last
/// group, using the same forgiving spelling rules as recovery itself.
enum RecoveryCodeConfirmation {

    /// Placeholder for the confirmation field.
    static let placeholder = "Last 6 characters"

    /// The group the user is asked to type back (`XXXXXX` in
    /// `XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX`).
    static func expectedGroup(of code: String) -> String {
        String(code.split(separator: "-").last ?? Substring(code))
    }

    /// Whether `typed` matches the last group of `code`.
    static func matches(code: String, typed: String) -> Bool {
        let expected = normalize(expectedGroup(of: code))
        return !expected.isEmpty && normalize(typed) == expected
    }

    static func normalize(_ s: String) -> String {
        String(
            s.uppercased()
                .filter { $0 != "-" && !$0.isWhitespace }
                .map { c -> Character in
                    switch c {
                    case "O": "0"
                    case "I", "L": "1"
                    default: c
                    }
                }
        )
    }
}
