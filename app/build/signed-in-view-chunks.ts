import { readdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const VIEW_FOLDERS = ['admin', 'curate', 'review'];

/**
 * Glob patterns for the chunks of pages that need a session. Most visitors never
 * open them, so the service worker does not download them in advance. Read from
 * the folders, so a new page is covered without a change here.
 */
export function signedInViewChunks(): string[] {
  const views = VIEW_FOLDERS.flatMap((folder) =>
    readdirSync(fileURLToPath(new URL(`../src/views/${folder}`, import.meta.url)))
      .filter((file) => file.endsWith('.vue'))
      .map((file) => file.slice(0, -'.vue'.length))
  );
  return [...views, 'UserView'].map((view) => `**/${view}-*.{js,css}`);
}
