// What is being written to the agent. As ChatDraft on macOS (FolioChat/ChatDraft.swift).

/** The part of a draft that asks for a list, and where: all of "/…" (actions, skills, commands), or the "@…" (papers) before
 *  the caret that is not an address's (a@b.org). */
export function trigger(draft: string, caret = draft.length): { index: number; text: string } | null {
  const found = /^\/\S*$/.exec(draft) ?? /(?<![A-Za-z0-9._%+-])@[^\s@]*$/.exec(draft.slice(0, caret));
  return found && { index: found.index, text: found[0] };
}

/** `42%（84K / 200K）` of the agent's context. */
export function contextWords({ used, size }: { used: number; size: number }): string[] {
  const short = (tokens: number) => tokens >= 1e6 ? `${Math.round(tokens / 1e5) / 10}M` : `${Math.round(tokens / 1000)}K`;
  return [`${Math.round(Math.min(1, used / size) * 100)}%`, short(used), short(size)];
}
