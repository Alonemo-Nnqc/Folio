import Foundation

/// Who makes a model, from its name (CHAT-03): the model menu shows each provider's own logo and groups models by it.
/// The same table is in shared/agent-chat/src/providers.ts for Windows.
public enum ModelProviders {
    public struct Provider: Sendable, Hashable {
        /// Folio's service id, whose logo is the provider's ("service-<icon>" on macOS); nil when Folio has none.
        public let icon: String?
        public let name: String
    }

    /// The provider named before a "/" (pi, opencode, OpenRouter …), else the one whose models are called so.
    public static func provider(of model: String) -> Provider? {
        let lower = model.lowercased()
        if let slash = lower.firstIndex(of: "/") {
            let prefix = String(lower[..<slash])
            if let provider = byPrefix[prefix] { return provider }
            // Routers and hosts ("openrouter/anthropic/claude…"): what follows says whose model it is.
            if let inner = provider(of: String(model[model.index(after: slash)...])) { return inner }
            if let host = hosts[prefix] { return host }
            return nil
        }
        return byName.first { lower.range(of: $0.pattern, options: .regularExpression) != nil }?.provider
    }

    /// The model's own name, without the provider in front ("deepseek/deepseek-flash" → "deepseek-flash").
    public static func shortName(_ model: String) -> String {
        guard let slash = model.lastIndex(of: "/") else { return model }
        return String(model[model.index(after: slash)...])
    }

    static let openAI = Provider(icon: "openai", name: "OpenAI")
    static let anthropic = Provider(icon: "anthropic", name: "Anthropic")
    static let google = Provider(icon: "gemini", name: "Google")
    static let deepSeek = Provider(icon: "deepseek", name: "DeepSeek")
    static let xAI = Provider(icon: "grok", name: "xAI")
    static let zhipu = Provider(icon: "zhipu", name: String(localized: "智谱", bundle: .module))
    static let qwen = Provider(icon: "aliyundashscope", name: String(localized: "通义千问", bundle: .module))
    static let moonshot = Provider(icon: "kimicli", name: "Moonshot")
    static let tencent = Provider(icon: "tencentmechinetranslation", name: String(localized: "腾讯混元", bundle: .module))
    static let mistral = Provider(icon: nil, name: "Mistral")
    static let minimax = Provider(icon: nil, name: "MiniMax")
    static let meta = Provider(icon: nil, name: "Meta")

    static let byPrefix: [String: Provider] = [
        "openai": openAI, "anthropic": anthropic, "claude": anthropic,
        "google": google, "gemini": google, "vertex": google, "google-vertex": google, "vertex_ai": google,
        "deepseek": deepSeek, "xai": xAI, "x-ai": xAI, "grok": xAI,
        "zhipu": zhipu, "zhipuai": zhipu, "zai": zhipu, "z-ai": zhipu, "glm": zhipu, "bigmodel": zhipu,
        "qwen": qwen, "alibaba": qwen, "dashscope": qwen, "aliyun": qwen, "bailian": qwen,
        "moonshot": moonshot, "moonshotai": moonshot, "kimi": moonshot,
        "tencent": tencent, "hunyuan": tencent,
        "mistral": mistral, "mistralai": mistral, "minimax": minimax, "meta": meta, "meta-llama": meta,
    ]

    /// Services that serve others' models: shown when the model's own maker cannot be told.
    static let hosts: [String: Provider] = [
        "openrouter": Provider(icon: nil, name: "OpenRouter"), "groq": Provider(icon: "groq", name: "Groq"),
        "siliconflow": Provider(icon: "siliconflow", name: "SiliconFlow"), "ollama": Provider(icon: "ollama", name: "Ollama"),
        "lmstudio": Provider(icon: "lmstudio", name: "LM Studio"), "modelscope": Provider(icon: "modelscope", name: "ModelScope"),
        "azure": Provider(icon: "azureopenai", name: "Azure"), "github-copilot": Provider(icon: "copilotcli", name: "GitHub Copilot"),
    ]

    static let byName: [(pattern: String, provider: Provider)] = [
        (#"^(gpt|chatgpt|o[1-9]([-.]|$)|codex)"#, openAI),
        (#"(claude|^opus|^sonnet|^haiku)"#, anthropic),
        (#"(gemini|gemma)"#, google),
        (#"deepseek"#, deepSeek),
        (#"grok"#, xAI),
        (#"(^glm|chatglm)"#, zhipu),
        (#"(qwen|qwq)"#, qwen),
        (#"(kimi|moonshot)"#, moonshot),
        (#"hunyuan"#, tencent),
        (#"(mistral|codestral|devstral|magistral)"#, mistral),
        (#"(minimax|abab)"#, minimax),
        (#"llama"#, meta),
    ]
}
