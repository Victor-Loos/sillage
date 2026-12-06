import Foundation

public enum SyntaxProfile: String, Codable, CaseIterable, Sendable, Hashable, Identifiable {
    case accurate, balanced
    public var id: String { rawValue }
    public var label: String { self == .accurate ? "Précision" : "Équilibré" }
    public static var recommended: Self {
        if let resources = Bundle.main.resourceURL,
           let data = try? Data(contentsOf: resources.appendingPathComponent("Resources/Syntax/prepared.json")),
           data.count <= 4096,
           let receipt = try? JSONDecoder().decode(PreparedProfiles.self, from: data),
           let profile = Self(rawValue: receipt.defaultProfile),
           receipt.profiles.contains(profile.rawValue) {
            return profile
        }
        #if os(macOS) && arch(arm64)
        return .accurate
        #else
        return .balanced
        #endif
    }
    private struct PreparedProfiles: Decodable {
        var defaultProfile: String
        var profiles: [String]
    }
}
