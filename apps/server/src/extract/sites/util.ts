/** Helpers shared by the adapters for social posts. */

export const parseDate = (s: string | undefined) => {
  const d = s ? new Date(s) : null;
  return d && !Number.isNaN(d.getTime()) ? d.toISOString() : null;
};

/** The first line of a post, shortened, as a title (posts have none). */
export function titleOf(text: string): string | null {
  const line = text
    .split("\n")
    .find((l) => l.trim())
    ?.trim();
  if (!line) return null;
  const chars = [...line];
  return chars.length > 60 ? `${chars.slice(0, 60).join("")}…` : line;
}
