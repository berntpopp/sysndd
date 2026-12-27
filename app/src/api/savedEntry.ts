// app/src/api/savedEntry.ts
/**
 * Reads the row id out of a review/status write response.
 *
 * `entry` has several wire shapes: a bare id, an unboxed Plumber scalar
 * (`[42]`), or a one-row tibble (`[{ review_id: 42 }]`). The id can differ from
 * the one that was sent: saving a change to an approved row creates a new
 * pending row and leaves the approved one alone, so callers must keep working
 * with the returned id.
 */
export function savedEntryId(response: unknown, idField: 'review_id' | 'status_id'): number | null {
  let entry: unknown = (response as { entry?: unknown } | null | undefined)?.entry;
  if (Array.isArray(entry)) entry = entry[0];
  if (entry !== null && typeof entry === 'object') {
    entry = (entry as Record<string, unknown>)[idField];
    if (Array.isArray(entry)) entry = entry[0];
  }
  if (entry === null || entry === undefined || entry === '') return null;
  const id = Number(entry);
  return Number.isInteger(id) && id > 0 ? id : null;
}
