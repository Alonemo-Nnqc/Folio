import { Sparkles } from "lucide-react";

/** Logos drawn in one colour (they follow the text colour); the others keep their brand colours. */
const MONO = new Set(["apple", "clinecli", "copilotcli", "cursoragent", "gooseagent", "grok", "grokcli", "groq", "kimicli", "lmstudio", "ollama", "openai", "opencode"]);
const KNOWN = new Set([...MONO, "google", "bing", "claudecode", "codex", "geminicli", "qwencode", "antigravitycli", "kirocli", "ampcli", "openclawagent", "deepseekharness", "codebuddy", "hermesagent", "picli",
  "anthropic", "gemini", "deepseek", "aliyundashscope", "qwenmt", "zhipu", "siliconflow", "modelscope", "azureopenai", "deepl", "azure", "tencentmechinetranslation"]);

/** The logo's URL and whether it takes the text colour, for pages drawn outside React (the chat transcript). */
export function serviceLogoSource(id: string): { url: string; mono: boolean } | null {
  return KNOWN.has(id) ? { url: `services/${id}.svg`, mono: MONO.has(id) } : null;
}

/** A translation service's official logo; the AI sparkles for those without one. */
export function ServiceLogo({ id, size = 16 }: { id: string; size?: number }) {
  const style = { width: size, height: size };
  if (!KNOWN.has(id)) return <span className="svc-logo" style={style}><Sparkles size={size * 0.85} strokeWidth={1.8} /></span>;
  const url = `services/${id}.svg`;
  return MONO.has(id)
    ? <span className="svc-logo mono" style={{ ...style, WebkitMaskImage: `url(${url})`, maskImage: `url(${url})` }} />
    : <img className="svc-logo" src={url} alt="" style={style} draggable={false} />;
}
