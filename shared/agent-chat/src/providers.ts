/** Who makes a model, from its name (CHAT-03): the model menu shows each provider's own logo and groups models by it.
 *  Port of macos/Packages/FolioCore/Sources/FolioChat/ModelProviders.swift; keep the two in step. */
export interface ModelProvider {
  /** Folio's service id, whose logo is the provider's; null when Folio has none. */
  icon: string | null;
  name: string;
}

const openAI = { icon: "openai", name: "OpenAI" };
const anthropic = { icon: "anthropic", name: "Anthropic" };
const google = { icon: "gemini", name: "Google" };
const deepSeek = { icon: "deepseek", name: "DeepSeek" };
const xAI = { icon: "grok", name: "xAI" };
const zhipu = { icon: "zhipu", name: "智谱" };
const qwen = { icon: "aliyundashscope", name: "通义千问" };
const moonshot = { icon: "kimicli", name: "Moonshot" };
const tencent = { icon: "tencentmechinetranslation", name: "腾讯混元" };
const mistral = { icon: null, name: "Mistral" };
const minimax = { icon: null, name: "MiniMax" };
const meta = { icon: null, name: "Meta" };

const byPrefix: Record<string, ModelProvider> = {
  openai: openAI, anthropic, claude: anthropic,
  google, gemini: google, vertex: google, "google-vertex": google, vertex_ai: google,
  deepseek: deepSeek, xai: xAI, "x-ai": xAI, grok: xAI,
  zhipu, zhipuai: zhipu, zai: zhipu, "z-ai": zhipu, glm: zhipu, bigmodel: zhipu,
  qwen, alibaba: qwen, dashscope: qwen, aliyun: qwen, bailian: qwen,
  moonshot, moonshotai: moonshot, kimi: moonshot,
  tencent, hunyuan: tencent,
  mistral, mistralai: mistral, minimax, meta, "meta-llama": meta,
};

/** Services that serve others' models: shown when the model's own maker cannot be told. */
const hosts: Record<string, ModelProvider> = {
  openrouter: { icon: null, name: "OpenRouter" }, groq: { icon: "groq", name: "Groq" },
  siliconflow: { icon: "siliconflow", name: "SiliconFlow" }, ollama: { icon: "ollama", name: "Ollama" },
  lmstudio: { icon: "lmstudio", name: "LM Studio" }, modelscope: { icon: "modelscope", name: "ModelScope" },
  azure: { icon: "azureopenai", name: "Azure" }, "github-copilot": { icon: "copilotcli", name: "GitHub Copilot" },
};

const byName: [RegExp, ModelProvider][] = [
  [/^(gpt|chatgpt|o[1-9]([-.]|$)|codex)/, openAI],
  [/(claude|^opus|^sonnet|^haiku)/, anthropic],
  [/(gemini|gemma)/, google],
  [/deepseek/, deepSeek],
  [/grok/, xAI],
  [/(^glm|chatglm)/, zhipu],
  [/(qwen|qwq)/, qwen],
  [/(kimi|moonshot)/, moonshot],
  [/hunyuan/, tencent],
  [/(mistral|codestral|devstral|magistral)/, mistral],
  [/(minimax|abab)/, minimax],
  [/llama/, meta],
];

/** The provider named before a "/" (pi, opencode, OpenRouter …), else the one whose models are called so. */
export function modelProvider(model: string): ModelProvider | null {
  const lower = model.toLowerCase();
  const slash = lower.indexOf("/");
  if (slash >= 0) {
    const prefix = lower.slice(0, slash);
    if (byPrefix[prefix]) return byPrefix[prefix];
    return modelProvider(model.slice(slash + 1)) ?? hosts[prefix] ?? null;
  }
  return byName.find(([pattern]) => pattern.test(lower))?.[1] ?? null;
}

/** The model's own name, without the provider in front ("deepseek/deepseek-flash" → "deepseek-flash"). */
export function modelShortName(model: string): string {
  const slash = model.lastIndexOf("/");
  return slash >= 0 ? model.slice(slash + 1) : model;
}

/** Choices grouped by provider, in the order the agent lists them. */
export function groupModels<T extends { value: string; name: string }>(choices: T[]): { name: string; icon: string | null; choices: T[] }[] {
  const groups: { key: string; name: string; icon: string | null; choices: T[] }[] = [];
  for (const choice of choices) {
    const provider = modelProvider(choice.value) ?? modelProvider(choice.name);
    const key = provider?.name ?? "";
    const group = groups.find((g) => g.key === key);
    if (group) group.choices.push(choice);
    else groups.push({ key, name: provider?.name ?? "", icon: provider?.icon ?? null, choices: [choice] });
  }
  return groups;
}
