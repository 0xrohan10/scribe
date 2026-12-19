import Core
import Intelligence

/// Registers selectable providers. Add an adapter in ScribeKit and a `register` call here.
enum Providers {
    static let llm: ProviderRegistry<any LLMProvider> = {
        var r = ProviderRegistry<any LLMProvider>()
        r.register(.init(id: "anthropic", displayName: "Anthropic Claude", needsAPIKey: true, defaultModel: AnthropicProvider.defaultModel)) { AnthropicProvider(config: $0) }
        r.register(.init(id: "openai-compatible", displayName: "OpenAI (or compatible)", needsBaseURL: true, defaultModel: "gpt-4.1", defaultBaseURL: OpenAICompatibleProvider.defaultBaseURL)) { OpenAICompatibleProvider(config: $0) }
        return r
    }()

    static let webSearch: ProviderRegistry<any WebSearchTool> = {
        var r = ProviderRegistry<any WebSearchTool>()
        r.register(.init(id: "parallel", displayName: "Parallel", needsAPIKey: true, defaultBaseURL: ParallelSearchTool.defaultBaseURL)) { ParallelSearchTool(config: $0) }
        return r
    }()

    static let searchGate: ProviderRegistry<any SearchGate> = {
        var r = ProviderRegistry<any SearchGate>()
        r.register(.init(id: "jev", displayName: "TypeSafe Jev", needsAPIKey: true, defaultModel: JevSearchGate.defaultModel, defaultBaseURL: JevSearchGate.defaultBaseURL)) { JevSearchGate(config: $0) }
        return r
    }()
}
