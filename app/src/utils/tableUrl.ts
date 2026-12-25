// utils/tableUrl.ts
//
// URL helpers shared by every table whose sort, filter and page live in the
// query string: building the query, writing it to the address bar, and turning
// it into a link the user can share.

/** Opaque cursor of the API's cursor pagination (entity id, PMID, symbol, ...). */
export type TableCursor = string | number;

export interface TableUrlState {
  sort: string;
  filter: string;
  pageAfter: unknown;
  pageSize: number | string;
}

/**
 * The first page has no cursor. Plumber reports "no such page" as `"null"`, and
 * the API takes 0 for the first page, so all empty forms collapse to 0. Real
 * cursors keep their type: many tables use string ids such as "PMID:123".
 */
export function normalizeCursor(value: unknown): TableCursor {
  if (typeof value === 'number') return Number.isFinite(value) ? value : 0;
  if (typeof value !== 'string' || value === '' || value === '0' || value === 'null') return 0;
  return value;
}

/** Query string for a table state. Values are encoded, so any search text survives. */
export function buildTableQuery(state: TableUrlState): string {
  const params = new URLSearchParams();
  if (state.sort) params.set('sort', state.sort);
  if (state.filter) params.set('filter', state.filter);
  const cursor = normalizeCursor(state.pageAfter);
  if (cursor !== 0) params.set('page_after', String(cursor));
  params.set('page_size', String(state.pageSize));
  return params.toString();
}

/**
 * Rewrites the address bar without a router navigation (which would remount the
 * table). vue-router keeps the entry's own URL in `history.state.current` and
 * writes it back on the next push, so that field has to follow the new URL;
 * otherwise the browser's Back button returns to the unfiltered page.
 *
 * @param url - Path with query and hash, without the origin.
 */
export function replaceBrowserUrl(url: string): void {
  const base = (import.meta.env.BASE_URL || '/').replace(/\/$/, '');
  const current = base && url.startsWith(`${base}/`) ? url.slice(base.length) : url;
  window.history.replaceState({ ...window.history.state, current }, '', url);
}

/** Absolute link that reopens the table in this state, on the site being used. */
export function buildTableShareUrl(
  state: TableUrlState,
  path: string = window.location.pathname
): string {
  return `${window.location.origin}${path}?${buildTableQuery(state)}`;
}

/** Resolves to false when the browser has no clipboard access or refuses it. */
export async function copyTextToClipboard(text: string): Promise<boolean> {
  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return false;
  }
}
