import Foundation
import Darwin

public enum VoiceEndpointValidationResult: Equatable, Sendable {
    case valid(url: URL, isLocalOrLoopback: Bool)
    case invalidFormat
    case insecurePublicHTTP
}

/// Strict ASR endpoint validator independent of BridgeServerValidator.
public enum VoiceEndpointValidator {
    public static func validate(_ rawURL: String) -> VoiceEndpointValidationResult {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: { $0.isWhitespace }),
              let components = URLComponents(string: trimmed),
              let rawScheme = components.scheme?.lowercased(),
              (rawScheme == "http" || rawScheme == "https"),
              let rawHost = components.host?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawHost.isEmpty,
              let url = components.url else {
            return .invalidFormat
        }

        let isLocal = isStrictLocalOrLoopbackHost(rawHost)
        if rawScheme == "http" && !isLocal {
            return .insecurePublicHTTP
        }
        return .valid(url: url, isLocalOrLoopback: isLocal)
    }

    public static func isStrictLocalOrLoopbackHost(_ rawHost: String) -> Bool {
        var host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        if let zoneIndex = host.firstIndex(of: "%") {
            host = String(host[..<zoneIndex])
        }
        guard !host.isEmpty else { return false }

        if host == "localhost" {
            return true
        }
        if host.hasSuffix(".local"), host.count > ".local".count {
            let prefix = host.dropLast(".local".count)
            if !prefix.isEmpty && !prefix.hasSuffix(".") {
                return true
            }
        }

        // Strict IPv4 validation via inet_pton
        var addr4 = in_addr()
        if inet_pton(AF_INET, host, &addr4) == 1 {
            let ip = UInt32(bigEndian: addr4.s_addr)
            // 127.0.0.0/8 (loopback)
            if (ip & 0xFF00_0000) == 0x7F00_0000 { return true }
            // 10.0.0.0/8 (RFC 1918)
            if (ip & 0xFF00_0000) == 0x0A00_0000 { return true }
            // 172.16.0.0/12 (RFC 1918)
            if (ip & 0xFFF0_0000) == 0xAC10_0000 { return true }
            // 192.168.0.0/16 (RFC 1918)
            if (ip & 0xFFFF_0000) == 0xC0A8_0000 { return true }
            // 169.254.0.0/16 (link-local)
            if (ip & 0xFFFF_0000) == 0xA9FE_0000 { return true }
            return false
        }

        // Strict IPv6 validation via inet_pton
        var addr6 = in6_addr()
        if inet_pton(AF_INET6, host, &addr6) == 1 {
            let bytes = withUnsafeBytes(of: &addr6) { Array($0) }
            guard bytes.count == 16 else { return false }
            // ::1 loopback
            if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 {
                return true
            }
            // RFC 4193 ULA fc00::/7
            if (bytes[0] & 0xFE) == 0xFC {
                return true
            }
            return false
        }

        return false
    }
}
