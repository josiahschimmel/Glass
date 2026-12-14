import Foundation

enum AdvisorySeverity: String {
    case mild, moderate, severe
    var label: String { rawValue.capitalized }
    var rank: Int { self == .severe ? 2 : (self == .moderate ? 1 : 0) }
}

struct ParentalAdvisory: Hashable, Identifiable {
    var id: String { label }
    let label: String
    let severity: AdvisorySeverity
}

/// IMDb parents-guide advisories (same source as the Android app), each
/// category collapsed to its dominant severity.
enum ParentalGuideService {
    private static let cache = ResponseCache<[ParentalAdvisory]>(capacity: 128, ttl: 24 * 3600)
    private static let categories: [(String, String)] = [
        ("SEXUAL_CONTENT", "Sex & Nudity"), ("VIOLENCE", "Violence & Gore"), ("PROFANITY", "Profanity"),
        ("ALCOHOL_DRUGS", "Alcohol & Drugs"), ("FRIGHTENING_INTENSE_SCENES", "Frightening"),
    ]

    static func guide(imdbID: String) async -> [ParentalAdvisory] {
        guard imdbID.hasPrefix("tt") else { return [] }
        if let hit = cache.get(imdbID) { return hit }
        guard let url = URL(string: "https://api.tiffara.com/titles/\(imdbID)/parentsGuide"),
              let obj = try? await HTTP.jsonObject(HTTP.request(url, timeout: 15)),
              let list = (obj as? [String: Any])?["parentsGuide"] as? [[String: Any]] else { return [] }
        var byCat: [String: [[String: Any]]] = [:]
        for c in list {
            guard let cat = (c["category"] as? String)?.uppercased() else { continue }
            byCat[cat] = c["severityBreakdowns"] as? [[String: Any]] ?? []
        }
        var out: [ParentalAdvisory] = []
        for (key, label) in categories {
            guard let b = byCat[key] else { continue }
            let votes = b.map { (($0["severityLevel"] as? String ?? "").lowercased(), $0["voteCount"] as? Int ?? 0) }
            let ranked = votes.filter { $0.0 != "none" }.sorted { $0.1 > $1.1 }
            guard let top = ranked.first, top.1 > 0 else { continue }
            if let none = votes.first(where: { $0.0 == "none" }), none.1 > top.1 { continue }
            if let sev = AdvisorySeverity(rawValue: top.0) { out.append(ParentalAdvisory(label: label, severity: sev)) }
        }
        cache.set(imdbID, out)
        return out
    }
}
