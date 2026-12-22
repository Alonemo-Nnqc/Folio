// The transcript's data, as both apps send it: the stored message JSON (chatMessage.content) plus id, role and
// whether the agent is still writing it.

export type ToolKind = "read" | "edit" | "delete" | "move" | "search" | "execute" | "think" | "fetch" | "switch_mode" | "other";
export type ToolStatus = "pending" | "in_progress" | "completed" | "failed";

export interface ToolCall {
  id: string;
  title: string;
  kind: ToolKind;
  status: ToolStatus;
  input?: string;
  output?: string;
  locations?: string[];
}

export type PermissionAnswer = "allow_once" | "allow_for_chat" | "reject" | "cancelled";

export type Block =
  | { type: "text"; text: string }
  | { type: "thought"; text: string; seconds: number | null }
  | { type: "tool"; call: ToolCall }
  | { type: "plan"; entries: { content: string; status: "pending" | "in_progress" | "completed" }[] }
  | { type: "permission"; id: string; call: ToolCall; answer: PermissionAnswer | null }
  | { type: "quote"; text: string; page: number | null; label: string | null }
  | { type: "context"; labels: string[] }
  | { type: "error"; kind: string; message: string; action?: string | null }
  /** The user stopped the answer here. */
  | { type: "stopped" };

/** Who wrote an answer (a chat can move between agents): the agent and its model and level, with how the app shows
 *  the agent — its name and logo (`template`: a one-colour logo that takes the text colour). */
export interface Author {
  agent: string;
  model?: string | null;
  effort?: string | null;
  name?: string;
  icon?: string | null;
  template?: boolean;
}

export interface Message {
  id: string;
  role: "user" | "assistant";
  blocks: Block[];
  streaming?: boolean;
  /** When the answer being written was asked for (milliseconds since 1970). */
  since?: number;
  author?: Author;
  usage?: { inputTokens?: number; outputTokens?: number; contextUsed?: number; contextSize?: number };
}

/** A paper of the chat, for turning `[P2 p.5]` into a link. */
export interface Paper {
  label: string;
  itemId: string;
  title: string;
}

/** What the transcript asks the app to do. */
export type Outgoing =
  | { type: "cite"; itemId: string | null; label: string | null; page: number; quote: string | null }
  | { type: "permission"; id: string; answer: PermissionAnswer }
  /** `code`: only a block of code of it, whose button says that it was copied. */
  | { type: "copy"; messageId: string; text: string; code?: boolean }
  | { type: "insertNote"; messageId: string; text: string }
  | { type: "askAbout"; text: string }
  | { type: "openLink"; url: string }
  | { type: "errorAction"; action: string }
  /** A figure tour needs its figure: the app cuts it out of the PDF and answers with setFigure(id, …). */
  | { type: "figure"; id: string; itemId: string | null; label: string | null; page: number; figure: string | null; anchors: string[][] }
  /** ⤢: the figure tour on a canvas of its own (the app opens one and mounts it with `data`). */
  | { type: "figureCanvas"; data: import("./figure").FigureData; index: number }
  /** The canvas asks to be closed (Esc). */
  | { type: "figureClose" }
  /** Boxes adjusted by hand on the canvas (all of the figure's, null where found in the picture): the app keeps them
   *  with the chat and gives them back with the figure (`FigureResult.manual`). */
  | { type: "figureBoxes"; id: string; manual: (import("./figure").ManualRect | null)[] }
  | { type: "ready" };

/** The words the transcript shows, in the app's language. */
export interface Labels {
  thinking: string;
  thoughtFor: string; // "思考了 %@ 秒"
  seconds?: string; // "%@ 秒": how long the answer has been under way
  allowOnce: string;
  allowForChat: string;
  reject: string;
  allowed: string;
  rejected: string;
  cancelled: string;
  wantsTo: string;
  copy: string;
  copied: string;
  insertNote: string;
  inserted: string;
  askAbout: string;
  newMessages: string;
  added: string;
  plan: string;
  page: string; // "第 %@ 页"
  input: string;
  output: string;
  steps: string; // "%@ 个步骤"
  answeredBy: string; // "以下由 %@ 回答"
  figureLoading: string; // "正在取出 %@…"
  figureOpen: string; // "在阅读器中打开这一页"
  figureExpand: string; // "在画布中展开"
  figureWhole: string; // "整张图"
  /** What a folded run of steps did, by kind of step: "读取 %@ 处", "运行 %@ 条命令"… (defaults in render.ts). */
  stepKinds?: Partial<Record<"read" | "search" | "execute" | "edit" | "fetch" | "other", string>>;
  contents?: string; // "目录"
  stopped?: string; // "已停止"
  figureAdjust?: string; // "拖动方框或它的四角可调整范围"
  figureReset?: string; // "恢复自动识别"
  errorActions: Record<string, string>;
}
