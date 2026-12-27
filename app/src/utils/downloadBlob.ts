// utils/downloadBlob.ts

/**
 * Saves a blob under the given file name. The temporary link and object URL are
 * released again; an object URL that is never revoked keeps the whole file in
 * memory until the tab closes.
 */
export function downloadBlob(blob: Blob, filename: string): void {
  const url = window.URL.createObjectURL(blob);
  const link = document.createElement('a');
  link.href = url;
  link.setAttribute('download', filename);
  document.body.appendChild(link);
  try {
    link.click();
  } finally {
    document.body.removeChild(link);
    window.URL.revokeObjectURL(url);
  }
}
