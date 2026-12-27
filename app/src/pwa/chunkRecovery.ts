// pwa/chunkRecovery.ts
//
// A deployment removes the previous build's chunks from the server. A tab that
// still runs the previous build then cannot open pages it has not loaded yet.
// Only a reload helps, but a reload also discards everything typed into the page:
//
// - Leaving a public page: the navigation is completed by loading the target from
//   the server, at most once per target within ten minutes, whatever happens in
//   between, so nothing can turn this into a reload loop.
// - Anywhere else (signed-in pages, parts of a page): the user is asked.

import { readonly, ref } from 'vue';
import type { Router } from 'vue-router';
import { requiresSignIn } from '@/router/signInRedirect';
import { withServerShell, withoutServerShell } from './navigation';

const RELOADS_KEY = 'sysndd.chunkRecovery.reloads';
const RELOAD_PAUSE_MS = 10 * 60 * 1000;

/** Set while something could not be loaded; `target` is the page to open on reload. */
const failure = ref<{ target: string } | null>(null);
export const chunkLoadFailure = readonly(failure);

/** Errors Vite reported as failed chunk loads; the router receives the same objects. */
const chunkErrors = new WeakSet<object>();

/** False when this target was reloaded recently, or when that cannot be remembered. */
function claimReload(target: string): boolean {
  try {
    const now = Date.now();
    const reloads: Record<string, number> = JSON.parse(sessionStorage.getItem(RELOADS_KEY) ?? '{}');
    if (now - (reloads[target] ?? 0) < RELOAD_PAUSE_MS) return false;
    sessionStorage.setItem(RELOADS_KEY, JSON.stringify({ ...reloads, [target]: now }));
    return true;
  } catch {
    return false;
  }
}

/** Offline or during the deployment a reload would replace the page with an error page. */
async function canReachServer(url: string): Promise<boolean> {
  try {
    return (await fetch(url, { cache: 'no-store' })).ok;
  } catch {
    return false;
  }
}

/** Loads the failed page from the server. Only call this when the user asked for it. */
export function reloadAfterChunkFailure(): void {
  window.location.assign(
    withServerShell(failure.value?.target ?? window.location.pathname + window.location.search)
  );
}

export function dismissChunkFailure(): void {
  failure.value = null;
}

/** Cleans the address after such a reload. Runs before the router reads it. */
export function removeServerShellMarker(): void {
  const { pathname, search, hash } = window.location;
  const clean = withoutServerShell(pathname + search + hash);
  if (clean !== pathname + search + hash) {
    window.history.replaceState(window.history.state, '', clean);
  }
}

export function installChunkRecovery(router: Router): void {
  window.addEventListener('vite:preloadError', (event) => {
    chunkErrors.add(event.payload);
    failure.value = { target: window.location.pathname + window.location.search };
  });

  router.onError(async (error: unknown, to, from) => {
    if (typeof error !== 'object' || error === null || !chunkErrors.has(error)) return;
    const target = router.resolve(to.fullPath).href;
    failure.value = { target };

    if (requiresSignIn(from)) return;
    const url = withServerShell(target);
    if (!(await canReachServer(url))) return;
    // The user may have gone on to another page in the meantime.
    if (failure.value?.target !== target || router.currentRoute.value !== from) return;
    if (claimReload(target)) window.location.assign(url);
  });

  router.afterEach((_to, _from, navigationFailure) => {
    if (!navigationFailure) dismissChunkFailure();
  });
}
