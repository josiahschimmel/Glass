import Foundation

/// Only the four read-only add-on endpoints opt in. Decoding happens after transport.
public enum AddonRetry {
    public static func delay(status: Int, retryAfter: String?, now: Date = Date()) -> TimeInterval? {
        guard [429, 502, 503, 504].contains(status) else { return nil }
        guard let value = retryAfter?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return 0.5 }

        // Retry-After is either an integer number of seconds or an HTTP date.
        if value.utf8.allSatisfy({ (48...57).contains($0) }), let seconds = Double(value) {
            return min(seconds, 2)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value) else { return 0.5 }
        return min(2, max(0, date.timeIntervalSince(now)))
    }

    public static func delay(error: Error) -> TimeInterval? {
        guard let error = error as? URLError else { return nil }
        switch error.code {
        case .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed:
            return 0.5
        default:
            return nil
        }
    }
}
