import Core
import Foundation

/// Non-secret preferences. API keys never live here; they're in the Keychain via `SecretStore`.
public struct AppSettings: Codable, Sendable, Equatable {
    public var llmProviderID: String = "anthropic"
    /// Client-side web search for Q&A. When unset, the AI provider's own hosted search is used if it has one.
    public var webSearchProviderID: String?
    /// Decides per question whether the web search is needed. When unset, every question searches.
    public var searchGateProviderID: String?
    /// Per-provider model override, keyed by provider id.
    public var models: [String: String] = [:]
    /// Per-provider base URL override, keyed by provider id.
    public var baseURLs: [String: URL] = [:]
    public var defaultTemplateID: String = SummaryTemplate.general.id
    /// First eligible Hex meeting start time, in Unix milliseconds. Nil means import is off.
    public private(set) var hexImportEnabledSince: Int64?
    public var vocabulary = Vocabulary()

    public init() {}

    public mutating func setHexImportEnabled(_ enabled: Bool, now: Date = .now) {
        guard enabled != (hexImportEnabledSince != nil) else { return }
        hexImportEnabledSince = enabled ? Int64((now.timeIntervalSince1970 * 1000).rounded(.up)) : nil
    }

    public init(from decoder: any Decoder) throws {
        // Decode field-by-field with defaults so adding a setting never resets the others.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        llmProviderID = try c.decodeIfPresent(String.self, forKey: .llmProviderID) ?? d.llmProviderID
        webSearchProviderID = try c.decodeIfPresent(String.self, forKey: .webSearchProviderID)
        searchGateProviderID = try c.decodeIfPresent(String.self, forKey: .searchGateProviderID)
        models = try c.decodeIfPresent([String: String].self, forKey: .models) ?? d.models
        baseURLs = try c.decodeIfPresent([String: URL].self, forKey: .baseURLs) ?? d.baseURLs
        defaultTemplateID = try c.decodeIfPresent(String.self, forKey: .defaultTemplateID) ?? d.defaultTemplateID
        hexImportEnabledSince = try c.decodeIfPresent(Int64.self, forKey: .hexImportEnabledSince)
        vocabulary = try c.decodeIfPresent(Vocabulary.self, forKey: .vocabulary) ?? d.vocabulary
    }

    /// Everything a provider factory needs: the Keychain key plus any model/base-URL overrides.
    public func config(for descriptor: ProviderDescriptor, secrets: any SecretStore) -> ProviderConfig {
        ProviderConfig(
            apiKey: secrets.secret(for: descriptor.secretKey),
            model: models[descriptor.id].flatMap { $0.isEmpty ? nil : $0 } ?? descriptor.defaultModel,
            baseURL: baseURLs[descriptor.id] ?? descriptor.defaultBaseURL)
    }
}

public struct SettingsStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let key = "scribe.settings.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> AppSettings {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
    }

    public func save(_ settings: AppSettings) {
        defaults.set(try? JSONEncoder().encode(settings), forKey: key)
    }
}
