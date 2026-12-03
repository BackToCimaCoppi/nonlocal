import Foundation

/// Scrubs plaintext API keys, authorization headers, and URL secrets before truncation.
public enum VoiceErrorRedactor {
    public static let placeholder = "[REDACTED]"
    public static let defaultMaxLength = 160
    public static let minimumLiteralSecretLength = 4

    private static let bearerRegex = try! NSRegularExpression(
        pattern: #"(?i)\bBearer\s+[^\s,;'"<>]+"#
    )
    private static let xApiKeyRegex = try! NSRegularExpression(
        pattern: #"(?i)\bX-Api-Key\s*([:=])\s*[^\s,;'"<>]+"#
    )
    private static let urlUserInfoRegex = try! NSRegularExpression(
        pattern: #"(https?://)([^/\s@]+)@"#,
        options: [.caseInsensitive]
    )
    private static let urlQuerySecretRegex = try! NSRegularExpression(
        pattern: #"(?i)([?&](?:api_key|key|token)=)([^&\s'"<>]+)"#
    )

    public static func redact(
        _ raw: String,
        activeKey: String? = nil,
        storedKeys: [String] = [],
        maxLength: Int = defaultMaxLength
    ) -> String {
        var result = raw
        var didRedact = false

        // 1. Literal replacement for active temporary key + stored Keychain keys (length >= 4)
        var candidates: [String] = []
        if let activeKey {
            let trimmed = activeKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= minimumLiteralSecretLength {
                candidates.append(trimmed)
            }
        }
        for key in storedKeys {
            let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.count >= minimumLiteralSecretLength {
                candidates.append(trimmed)
            }
        }
        let uniqueSecrets = Array(Set(candidates)).sorted { $0.count > $1.count }
        for secret in uniqueSecrets {
            if result.contains(secret) {
                result = result.replacingOccurrences(of: secret, with: placeholder)
                didRedact = true
            }
        }

        // 2. Regex scrubbing for Bearer tokens, X-Api-Key, URL userinfo, and sensitive query params
        let regexRules: [(NSRegularExpression, String)] = [
            (bearerRegex, "Bearer \(placeholder)"),
            (xApiKeyRegex, "X-Api-Key$1 \(placeholder)"),
            (urlUserInfoRegex, "$1\(placeholder)@"),
            (urlQuerySecretRegex, "$1\(placeholder)"),
        ]

        for (regex, template) in regexRules {
            let range = NSRange(result.startIndex..., in: result)
            if regex.firstMatch(in: result, options: [], range: range) != nil {
                result = regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: template)
                didRedact = true
            }
        }

        // 3. Truncate AFTER redaction, preserving [REDACTED] marker if redaction occurred past maxLength
        guard maxLength > 0, result.count > maxLength else {
            return result
        }

        let truncatedPrefix = String(result.prefix(maxLength))
        if didRedact && !truncatedPrefix.contains(placeholder) {
            let suffix = "... \(placeholder)"
            if maxLength > suffix.count {
                return String(result.prefix(maxLength - suffix.count)) + suffix
            }
            return String(placeholder.prefix(maxLength))
        }

        if maxLength > 3 {
            let candidate = String(result.prefix(maxLength - 3)) + "..."
            if didRedact && !candidate.contains(placeholder) {
                let suffix = "... \(placeholder)"
                if maxLength > suffix.count {
                    return String(result.prefix(maxLength - suffix.count)) + suffix
                }
            }
            return candidate
        }
        return truncatedPrefix
    }
}
