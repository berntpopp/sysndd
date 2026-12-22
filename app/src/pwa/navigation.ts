// pwa/navigation.ts
//
// Which page requests the service worker answers with its precached app shell.
// Used by vite.config.ts (service worker) and by the app, so it must not import
// anything.

/**
 * Marks a page request that must reach the server. The precached shell belongs to
 * the build that installed the service worker, so a plain reload would keep
 * loading an old build whose chunks a deployment has already removed.
 */
export const SERVER_SHELL_PARAM = 'app-refresh';

/** Tested by the service worker against path and query of a page request. */
export const NAVIGATION_DENYLIST: RegExp[] = [
  // Not part of the app: the server answers these itself. (`/mcp` is an app page.)
  /^\/(?:api|alb)(?:[/?]|$)/,
  // Files such as /sitemap.xml and /robots.txt. Gene symbols may contain a dot,
  // so this names the file types.
  /^[^?]*\.(?:xml|txt|json|pdf|csv|xlsx|zip|gz)(?:\?|$)/i,
  new RegExp(`[?&]${SERVER_SHELL_PARAM}=`),
];

/** The same page, served with the current app shell. */
export function withServerShell(url: string): string {
  const [page, hash] = url.split('#', 2);
  const separator = page.includes('?') ? '&' : '?';
  return `${page}${separator}${SERVER_SHELL_PARAM}=1${hash ? `#${hash}` : ''}`;
}

/** Removes the marker again. Leaves the rest of the query byte for byte as it was. */
export function withoutServerShell(url: string): string {
  const [page, hash] = url.split('#', 2);
  const [path, query = ''] = page.split('?', 2);
  const kept = query
    .split('&')
    .filter((pair) => pair && !pair.startsWith(`${SERVER_SHELL_PARAM}=`));
  return `${path}${kept.length ? `?${kept.join('&')}` : ''}${hash ? `#${hash}` : ''}`;
}
