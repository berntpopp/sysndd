// router/signInRedirect.ts
//
// Which pages need a session, and where to go after signing in. Kept apart from
// guards.ts: components use it, and guards.ts is part of the import cycle
// useAuth -> router -> routes -> guards -> useAuth.

import type { RouteLocationNormalizedLoaded } from 'vue-router';

// Tells a protected route from one whose guard only checks its parameters.
const authGuards = new WeakSet<object>();

export function markAuthGuard(guard: object): void {
  authGuards.add(guard);
}

/** True when the route can only be opened by a signed-in user. */
export function requiresSignIn(route: Pick<RouteLocationNormalizedLoaded, 'matched'>): boolean {
  return route.matched.some(({ beforeEnter }) =>
    [beforeEnter].flat().some((guard) => guard !== undefined && authGuards.has(guard))
  );
}

const signInListeners = new Set<() => void>();

/**
 * Registers a callback that runs before the app leaves a page because the session
 * ended, for example to store typed text. It runs synchronously, and before the
 * session is cleared, unless another tab has already done that.
 *
 * @returns Removes the callback again.
 */
export function beforeSignInRedirect(listener: () => void): () => void {
  signInListeners.add(listener);
  return () => signInListeners.delete(listener);
}

/** For the code that ends a session and redirects to the login page. */
export function announceSignInRedirect(): void {
  signInListeners.forEach((listener) => {
    try {
      listener();
    } catch (error) {
      console.error('A callback before the sign-in redirect failed:', error);
    }
  });
}

/**
 * The page to open after signing in, taken from the `redirect` query parameter.
 * Anything but a path of this app is ignored, so a crafted login link cannot send
 * the user to another site.
 */
export function loginRedirectTarget(redirect: unknown): string {
  const target = Array.isArray(redirect) ? redirect[0] : redirect;
  if (typeof target !== 'string' || !target.startsWith('/')) return '/';
  try {
    const { origin, pathname, search, hash } = new URL(target, window.location.origin);
    if (origin !== window.location.origin || /^\/login\/?$/i.test(pathname)) return '/';
    return pathname + search + hash;
  } catch {
    return '/';
  }
}
