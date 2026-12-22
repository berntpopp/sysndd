// utils/exportLimit.ts
import type { ToastVariant } from '@/types/components';

/** Rows the API returns at most for `page_size=all`, which every export asks for. */
export const MAX_EXPORT_ROWS = 10000;

/**
 * Tells the user that an export does not hold every matching row; the file itself
 * does not show it. Returns true when it did.
 */
export function warnAboutCutExport(
  matchingRows: number,
  makeToast: (message: string, title: string, variant: ToastVariant) => void
): boolean {
  if (matchingRows <= MAX_EXPORT_ROWS) return false;
  const [limit, total] = [MAX_EXPORT_ROWS, matchingRows].map((n) => n.toLocaleString('en-US'));
  makeToast(
    `The file holds the first ${limit} of ${total} matching rows. Use a filter to export the rest.`,
    'Export incomplete',
    'warning'
  );
  return true;
}
