import Core
import Foundation
import Testing

@testable import Settings

private struct MemorySecrets: SecretStore {
    let values: [String: String]
    func secret(for key: String) -> String? { values[key] }
    func setSecret(_ value: String?, for key: String) throws {}
}

@Suite struct SettingsTests {
    @Test func roundTripsThroughUserDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: "scribe.tests.\(UUID())"))
        let store = SettingsStore(defaults: defaults)
        var settings = AppSettings()
        settings.llmProviderID = "openai-compatible"
        settings.webSearchProviderID = "parallel"
        settings.searchGateProviderID = "jev"
        settings.setHexImportEnabled(true, now: Date(timeIntervalSince1970: 1234))
        settings.baseURLs["openai-compatible"] = URL(string: "http://localhost:11434/v1")
        settings.vocabulary = Vocabulary(entries: [VocabularyEntry(term: "Rohan", heardAs: "Rowan")])
        store.save(settings)
        #expect(store.load() == settings)
    }

    @Test func missingFieldsKeepDefaults() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"llmProviderID":"x"}"#.utf8))
        #expect(decoded.llmProviderID == "x")
        #expect(decoded.hexImportEnabledSince == nil)
    }

    @Test func loadsLegacySettingsWithoutResettingReviewOrImportPreferences() throws {
        let name = "scribe.tests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = """
            {"transcriptionProviderID":"whisperkit","systemAudioMode":"meetingApp","promptWhenMeetingDetected":true,
             "summarizeWhenMeetingEnds":true,"llmProviderID":"openai-compatible","models":{"openai-compatible":"test"},
             "defaultTemplateID":"sales","hexImportEnabledSince":1234000}
            """
        defaults.set(Data(legacy.utf8), forKey: "scribe.settings.v1")
        let settings = SettingsStore(defaults: defaults).load()
        #expect(settings.llmProviderID == "openai-compatible")
        #expect(settings.models["openai-compatible"] == "test")
        #expect(settings.defaultTemplateID == "sales")
        #expect(settings.hexImportEnabledSince == 1_234_000)
    }

    @Test func hexImportBoundaryChangesOnlyOnEnablement() {
        var settings = AppSettings()
        let first = Date(timeIntervalSince1970: 1_800_000_000.25)
        let later = first.addingTimeInterval(10)
        settings.setHexImportEnabled(true, now: first)
        settings.setHexImportEnabled(true, now: later)
        #expect(settings.hexImportEnabledSince == 1_800_000_000_250)
        settings.setHexImportEnabled(false)
        #expect(settings.hexImportEnabledSince == nil)
        settings.setHexImportEnabled(true, now: later)
        #expect(settings.hexImportEnabledSince == 1_800_000_010_250)
    }

    @Test func configMergesKeychainAndOverrides() {
        var settings = AppSettings()
        settings.models["anthropic"] = "claude-opus-5-5"
        let descriptor = ProviderDescriptor(id: "anthropic", displayName: "Claude", needsAPIKey: true, defaultModel: "claude-sonnet-5-5")
        let config = settings.config(for: descriptor, secrets: MemorySecrets(values: ["apiKey.anthropic": "sk"]))
        #expect(config == ProviderConfig(apiKey: "sk", model: "claude-opus-5-5"))

        settings.models["anthropic"] = ""
        #expect(settings.config(for: descriptor, secrets: MemorySecrets(values: [:])).model == "claude-sonnet-5-5")
    }
}
