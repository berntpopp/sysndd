// useAuth.ts
// SPA-only context; localStorage is always available at module load (Vite SPA, no SSR).
/**
 * Single owner of auth / session state for the SPA (Phase E.E7).
 *
 * Before this composable landed, five call sites (`router/routes.ts`,
 * `components/AppNavbar.vue`, `components/small/LogoutCountdownBadge.vue`,
 * `views/LoginView.vue`, `views/UserView.vue`) each reached into
 * `localStorage.token` / `localStorage.user` by hand, parsed the JWT payload
 * inline, and duplicated the "Bearer ${localStorage.getItem('token')}" header
 * pattern. `useAuth()` consolidates all of that into one typed API with
 * reactive state, so the 401 interceptor in `@/plugins/axios` is the only
 * other code path that mutates these keys.
 *
 * State model (module-level singleton)
 * ------------------------------------
 * Because there is exactly one authenticated session per browser tab, the
 * reactive refs are declared at module scope. Every `useAuth()` call returns
 * references to the same underlying state, so a `logout()` from the navbar
 * is immediately visible to a route guard on the next `isAuthenticated`
 * read. On first import, state is hydrated from `localStorage`. The Bearer
 * header is NOT written to `axios.defaults` — v11.0 closeout F1 moves the
 * header injection to the `apiClient` request interceptor, which reads
 * `useAuth().token.value` on every outbound call.
 *
 * Coordination with the axios 401 interceptor
 * -------------------------------------------
 * `@/plugins/axios` already owns the "saw a 401 → clear localStorage →
 * redirect to /Login" flow. That interceptor writes localStorage directly
 * (not through useAuth), so after an interceptor-triggered logout the
 * in-memory refs can drift. `handle401()` and `syncFromStorage()` re-read
 * localStorage so reactive state mirrors whatever the interceptor last
 * persisted. Callers that want to react to a 401 (for example, showing a
 * toast) can watch `isAuthenticated` or call `handle401()` from the
 * interceptor's catch path in a future refactor.
 *
 * Shape of the user payload
 * -------------------------
 * `/api/auth/signin` returns the R/Plumber scalar-array shape
 * (`user_role: ['Administrator']`, `exp: [1234567890]`, etc.). We preserve
 * the raw shape so every read site — route guards, badges, profile view —
 * sees the same structure they see today; only the reading mechanism
 * changes. `hasRole()` indexes into `user_role[0]` to hide this detail from
 * callers.
 *
 * Corrupted-payload resilience
 * ----------------------------
 * If a user manually corrupts `localStorage.user` (or a half-written key
 * survives a crash), `syncFromStorage()` catches `JSON.parse` failures and
 * treats the session as logged-out. Route guards therefore never throw
 * during navigation, which was the failure mode the P1 "auth state is
 * duplicated" review finding called out.
 */

import type { ComputedRef, Ref } from 'vue';
import { computed, ref } from 'vue';
// Ensure the axios plugin's initialisation side effects (baseURL, 401
// interceptor) have run before any outbound HTTP fires. After v11.0
// closeout F1 this plugin no longer seeds `axios.defaults.headers.common
// .Authorization`; the single source of truth for the Bearer header is
// the `apiClient` request interceptor in `@/api/client`, which reads
// `useAuth().token.value`.
import '@/plugins/axios';
// Delegate HTTP for refresh to the typed api/auth helper so all callers
// flow through one code path (apiClient + unwrapScalar + baseURL). Aliased
// to avoid shadowing the local `refresh` action exported by useAuth.
import { refresh as apiAuthRefresh } from '@/api/auth';
// Router import for `handle401()`'s navigation dispatch (W2 v11.1
// finish-hardening). `@/router/routes.ts` imports `useAuth()` for its
// guards — that creates a *value* cycle but not an *initialisation*
// cycle: `handle401()` only fires from the axios response interceptor,
// long after every module's module-level code has run. The bundler
// resolves the cycle by deferring the binding read to call time. The
// import is wrapped in a try/catch at use site below to keep the unit
// spec router-free.
import router from '@/router';
import { flushUnsavedWork } from '@/composables/useUnsavedWork';
import { requiresSignIn } from '@/router/signInRedirect';

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

/**
 * Shape of the user payload stored in `localStorage.user` (post Phase A1).
 * Mirrors `GET /api/auth/signin` as documented in
 * `api/config/openapi/schemas/inferred/api_auth_signin_GET.json` — R/Plumber
 * wraps every scalar in a one-element array.
 *
 * The fields listed here are the ones the SPA actually reads; additional
 * fields returned by the API are tolerated (the composable does not strip
 * them).
 */
export interface UserPayload {
  user_id: number[];
  user_name: string[];
  email: string[];
  user_role: string[];
  user_created: string[];
  abbreviation: string[];
  orcid: Record<string, unknown> | string[];
  exp: number[];
  [key: string]: unknown;
}

/**
 * Return type of `useAuth()`. Keeping this exported makes it easy for
 * Options-API components to annotate their `setup()` return value.
 */
export interface UseAuthReturn {
  // State (reactive)
  token: Ref<string | null>;
  user: Ref<UserPayload | null>;

  // Derived (computed)
  isAuthenticated: ComputedRef<boolean>;
  isExpired: ComputedRef<boolean>;

  // Actions
  login: (token: string, user: UserPayload) => void;
  logout: () => void;
  refresh: () => Promise<string>;
  /** Returns false when the page stays open, so the caller must show the error. */
  handle401: () => boolean;
  syncFromStorage: () => void;
  hasRole: (role: string) => boolean;
  /**
   * Hierarchy-aware role check (Viewer < Reviewer < Curator < Administrator).
   * Returns true when the current user's role is at least `role`. Mirrors the
   * server-side `role_levels` ladder in `api/core/middleware.R` so frontend
   * gating and the API rights check agree. Unlike `hasRole` (exact match),
   * `hasMinRole('Curator')` is also true for an Administrator.
   */
  hasMinRole: (role: string) => boolean;
}

/**
 * Role hierarchy mirroring `role_levels` in `api/core/middleware.R`. Higher
 * number == more privilege. Used by `hasMinRole` for hierarchy-aware gating.
 */
const ROLE_LEVELS: Record<string, number> = {
  Viewer: 1,
  Reviewer: 2,
  Curator: 3,
  Administrator: 4,
};

// ---------------------------------------------------------------------------
// Module-level singleton state
// ---------------------------------------------------------------------------

const TOKEN_KEY = 'token';
const USER_KEY = 'user';

const tokenRef = ref<string | null>(null);
const userRef = ref<UserPayload | null>(null);
let lastSyncedRawUser: string | null = null;

/**
 * Parse a JSON string and return `null` on any failure. Shared by
 * `syncFromStorage()` and used to keep the parse site in one place.
 *
 * Shape validation
 * ----------------
 * A successful `JSON.parse` is necessary but not sufficient: the SPA reads
 * `user.exp[0]` (expiry check) and `user.user_role[0]` (role gating) on
 * every navigation. If `localStorage.user` is set to a valid-but-wrong JSON
 * value (for example `'[]'` from a dev-tools typo, or `'null'`, or an object
 * missing `exp`/`user_role`), those reads would silently return `undefined`
 * and the session would appear authenticated to `isAuthenticated` while
 * failing every role check and exp calculation. We defensively require the
 * minimal shape the call sites rely on:
 *   - non-null, non-array object
 *   - `exp` is a non-empty `number[]` (expiry computations)
 *   - `user_role` is a non-empty `string[]` (router guards, badges)
 * Any failure is treated the same as corrupt JSON: `null`, handled upstream
 * as a logged-out state.
 */
function safeParseUser(raw: string | null): UserPayload | null {
  if (!raw) return null;
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return null;
  }
  // Reject null, primitives, and arrays (`typeof [] === 'object'`, so the
  // array guard is not redundant).
  if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
    return null;
  }
  const candidate = parsed as Record<string, unknown>;
  // `exp` must be a non-empty numeric array — `[0]` is what `isExpired`
  // reads. A missing or empty exp would make `isExpired` always false and
  // silently keep an expired session alive.
  const exp = candidate.exp;
  if (!Array.isArray(exp) || exp.length === 0 || typeof exp[0] !== 'number') {
    return null;
  }
  // `user_role` must be a non-empty string array — router guards resolve
  // `roles[0]`; an empty array would fail every guard anyway, so rejecting
  // here keeps `isAuthenticated` honest.
  const roles = candidate.user_role;
  if (!Array.isArray(roles) || roles.length === 0 || typeof roles[0] !== 'string') {
    return null;
  }
  return parsed as UserPayload;
}

/**
 * Re-read both keys from `localStorage` and mirror them into the module
 * refs. Called once at module load, on every `useAuth()` invocation (cheap —
 * just two `getItem` calls), and by `handle401()` after the axios
 * interceptor clears state.
 */
function syncFromStorage(): void {
  const rawToken = localStorage.getItem(TOKEN_KEY);
  const rawUser = localStorage.getItem(USER_KEY);

  tokenRef.value = rawToken;
  if (rawUser === null) {
    lastSyncedRawUser = null;
    if (userRef.value !== null) userRef.value = null;
  } else if (rawUser !== lastSyncedRawUser || userRef.value === null) {
    const parsed = safeParseUser(rawUser);
    userRef.value = parsed;
    lastSyncedRawUser = parsed !== null ? rawUser : null;
  }

  // Both-or-neither invariant
  // -------------------------
  // A session is only coherent when BOTH localStorage keys are present and
  // valid. Any half-state (dangling token, dangling user) is treated as
  // logged-out and actively cleaned up, so every observer sees the same
  // cleared state.
  //
  // - Dangling token (user missing/corrupt) would fail every role check
  //   and expiry calculation downstream.
  // - Dangling user (token missing) would trick components that only check
  //   `auth.user.value` (for example UserView.vue's mount hook) into firing
  //   unauthenticated API calls with no Bearer header. Pre-Copilot-Fix-2,
  //   syncFromStorage() only cleaned up the dangling-token case; Copilot
  //   flagged the asymmetry as a real leak path for stale user payloads.
  if (tokenRef.value && !userRef.value) {
    localStorage.removeItem(TOKEN_KEY);
    tokenRef.value = null;
    lastSyncedRawUser = null;
  } else if (!tokenRef.value && userRef.value) {
    localStorage.removeItem(USER_KEY);
    userRef.value = null;
    lastSyncedRawUser = null;
  }

  // v11.0 closeout F1: no `axios.defaults.headers.common.Authorization`
  // mutation here — the `apiClient` request interceptor (`@/api/client`)
  // is the single source of truth, reading `useAuth().token.value` on
  // every outbound call.
}

// Hydrate the reactive refs from `localStorage` once at module import time so
// `useAuth().token.value` and `.user.value` are in sync with the persisted
// session before the first outbound request fires. The Bearer header itself
// is no longer seeded anywhere — v11.0 closeout F1 moved that responsibility
// to the `apiClient` request interceptor (`@/api/client`), which reads
// `useAuth().token.value` on every outbound call.
syncFromStorage();

// Another tab renewed, ended or replaced the session. This only reads: the other tab
// writes the two keys one after the other, and the clean-up in `syncFromStorage()`
// could delete the first one before the second is there.
window.addEventListener('storage', ({ key }) => {
  if (key !== null && key !== TOKEN_KEY && key !== USER_KEY) return;
  const token = localStorage.getItem(TOKEN_KEY);
  const rawUser = localStorage.getItem(USER_KEY);
  const user = safeParseUser(rawUser);
  tokenRef.value = user ? token : null;
  userRef.value = token ? user : null;
  lastSyncedRawUser = token && user ? rawUser : null;
});

// ---------------------------------------------------------------------------
// Computed derivations
// ---------------------------------------------------------------------------

const isAuthenticated = computed<boolean>(() => tokenRef.value !== null && userRef.value !== null);

// Reactive wall-clock ref
// -----------------------
// `isExpired` compares `Date.now()` against `user.exp[0]`, but `Date.now()`
// is not reactive. Vue's computed caches its result until a tracked dep
// changes — without a reactive time source, `isExpired.value` would stay
// cached at its first-read result even as wall-clock time passes. Route
// guards avoided this because `useAuth()` → `syncFromStorage()` reassigns
// `userRef` on every navigation, invalidating the cache. Long-lived
// template bindings (v-if, display badges) would see stale values.
//
// Drive it from a 1-second tick so `isExpired.value` flips to true as
// real time passes (Copilot review). The 1-second cadence matches the
// existing ticker in `LogoutCountdownBadge.vue` and is overwhelmingly
// cheap compared to a navigation cycle.
const nowSecRef = ref<number>(Math.floor(Date.now() / 1000));
setInterval(() => {
  nowSecRef.value = Math.floor(Date.now() / 1000);
}, 1000);

const isExpired = computed<boolean>(() => {
  const exp = userRef.value?.exp?.[0];
  if (typeof exp !== 'number') return false;
  // Reads both the reactive tick (so the computed invalidates every second)
  // AND a fresh `Date.now()` — the setInterval may not have fired yet if
  // `login()` happens within the same second as module load, which would
  // otherwise leave `nowSecRef.value` one second behind real time and make
  // boundary tests (nowSec === exp) flake under fast CI runners.
  const nowSec = Math.max(nowSecRef.value, Math.floor(Date.now() / 1000));
  return nowSec >= exp;
});

// ---------------------------------------------------------------------------
// Actions
// ---------------------------------------------------------------------------

/**
 * Persist a fresh login: token + user payload → localStorage + reactive
 * state. The apiClient request interceptor (`@/api/client`) reads
 * `useAuth().token.value` on every outbound call, so setting the ref
 * here is the single source of truth for the Authorization header.
 *
 * @param token - The raw JWT string. `LoginView.vue` reads the Plumber
 *                scalar-array at `response.data[0]`; callers are expected
 *                to unwrap before passing in. We do NOT re-unwrap here so
 *                the type contract stays a simple `string`.
 * @param user  - The parsed `/api/auth/signin` response body.
 */
function login(token: string, user: UserPayload): void {
  const serializedUser = JSON.stringify(user);
  tokenRef.value = token;
  userRef.value = user;
  lastSyncedRawUser = serializedUser;
  localStorage.setItem(TOKEN_KEY, token);
  localStorage.setItem(USER_KEY, serializedUser);
  // v11.0 closeout F1: the `apiClient` request interceptor reads
  // `useAuth().token.value` and injects the Authorization header on
  // every outbound call. No axios default header mutation here.
}

/**
 * Clear the session: both localStorage keys and both refs. The apiClient
 * interceptor reads `useAuth().token.value` on the next outbound call,
 * so clearing the ref stops the Bearer header naturally — no axios
 * default header mutation required.
 *
 * Does NOT navigate — call sites that want a redirect handle
 * `$router.push(...)` themselves so this composable stays router-agnostic
 * and testable without mounting a router.
 */
function logout(): void {
  flushUnsavedWork();
  tokenRef.value = null;
  userRef.value = null;
  lastSyncedRawUser = null;
  localStorage.removeItem(TOKEN_KEY);
  localStorage.removeItem(USER_KEY);
  // v11.0 closeout F1: no axios default header mutation here — the
  // `apiClient` request interceptor reads `useAuth().token.value`, which
  // is now `null`, so subsequent calls naturally carry no Authorization.
}

/**
 * Call `GET /api/auth/refresh` with the current Bearer token and store the
 * returned JWT. The API returns a R/Plumber scalar-array, matching the
 * authenticate endpoint shape.
 *
 * Errors bubble so callers can decide whether to toast, logout, or retry.
 * The axios 401 interceptor already handles unauthorized refresh responses
 * by clearing localStorage and redirecting — we do not duplicate that
 * behaviour here.
 *
 * @returns The new token string.
 */
async function refresh(): Promise<string> {
  // Delegate the HTTP call to `api/auth.refresh` so every refresh flows
  // through one code path (apiClient → configured axios singleton → 401
  // interceptor → baseURL). Previously this function built an absolute
  // URL from `VITE_API_URL` and called `axios.get` directly, duplicating
  // logic that `api/auth.ts` already owned; Copilot flagged the
  // duplication as drift-prone. The helper runs the response through
  // `unwrapScalar`, so a well-formed `["token"]` comes back as the bare
  // string and a well-formed `"token"` is unchanged.
  //
  // Runtime shape validation still belongs here: `unwrapScalar` does NOT
  // type-check its argument, so a malformed 200 body (`{}`, `[null]`,
  // `[123]`, `[]`, numbers, nested arrays) returns whatever the coercion
  // path yields. Reject anything that is not a non-empty string BEFORE
  // mutating refs, localStorage, or the axios default header.
  const raw: unknown = await apiAuthRefresh();
  if (typeof raw !== 'string' || raw.length === 0) {
    throw new Error('Refresh returned invalid token shape');
  }
  const nextToken = raw;

  tokenRef.value = nextToken;
  localStorage.setItem(TOKEN_KEY, nextToken);
  // v11.0 closeout F1: no axios default header mutation — the
  // `apiClient` interceptor reads `useAuth().token.value` on the next
  // outbound call and picks up `nextToken` automatically.
  return nextToken;
}

/** True until the navigation to `/Login` has ended. */
let openingLogin = false;

/**
 * Single owner of 401 cleanup (v11.1 W2 finish-hardening).
 *
 * Pre-W2, the axios 401 interceptor at `@/plugins/axios` cleared
 * `localStorage` directly and called `useAuth().handle401()` only to
 * RE-READ the already-cleared state into the reactive refs. That split
 * ownership left a small reactive-drift window between the localStorage
 * write (interceptor) and the ref update (next `syncFromStorage()`),
 * during which reactive consumers (AppNavbar, route guards) could
 * observe stale `isAuthenticated`/`token` values.
 *
 * W2 collapses both halves of the cleanup into this one function. The
 * axios interceptor now delegates here; no other code path mutates the
 * `token`/`user` keys in `localStorage` to clear a session.
 *
 * Order matters
 * -------------
 * 1. Determine whether a session existed (so we know whether to fire the
 *    navigation dispatch — silent on no-op calls keeps us idempotent).
 * 2. Clear `localStorage` first — any downstream `syncFromStorage()` call
 *    that fires before navigation completes (e.g. another component
 *    re-reading state) sees the cleared keys.
 * 3. Clear the reactive refs — observers (navbar, guards) re-render with
 *    the logged-out state immediately.
 * 4. Dispatch navigation toward `/Login`. We prefer `router.push` when a
 *    router is available; fall back to `globalThis.__authNavTarget` for
 *    test/non-router contexts. The router is imported statically at module
 *    scope (`import router from '@/router'`). `@/router/routes.ts` imports
 *    `useAuth()` for guards, so this is a module-graph cycle, but the
 *    binding is only read when `handle401()` runs after startup rather than
 *    during module initialisation.
 *
 * Idempotency
 * -----------
 * Calling `handle401()` more than once is safe: while the login page opens, and
 * on it, further calls do nothing.
 *
 * Session ended in another tab
 * ----------------------------
 * There is nothing left to clear then. A page that needs a session still goes to
 * `/Login`; any other page stays open and the caller has to show the error.
 *
 * @returns Whether the user is on the way to `/Login`, or already there.
 */
function handle401(): boolean {
  const currentRoute = router?.currentRoute?.value;
  const wasLoggedIn =
    tokenRef.value !== null ||
    userRef.value !== null ||
    localStorage.getItem(TOKEN_KEY) !== null ||
    localStorage.getItem(USER_KEY) !== null;

  if (!wasLoggedIn) {
    if (openingLogin || currentRoute?.path === '/Login') return true;
    if (!currentRoute?.matched || !requiresSignIn(currentRoute)) return false;
  }

  flushUnsavedWork();

  // Clear persistence first, then reactive refs. Both observers (the
  // request interceptor reading `tokenRef.value`, and template bindings
  // watching `userRef`) see the logged-out state on the next tick.
  localStorage.removeItem(TOKEN_KEY);
  localStorage.removeItem(USER_KEY);
  tokenRef.value = null;
  userRef.value = null;
  lastSyncedRawUser = null;

  // Dispatch navigation. We do BOTH a router.push (for the running SPA)
  // and a globalThis.__authNavTarget assignment (for test contexts and
  // any non-router caller). The global key is harmless in production —
  // nothing reads it outside the W2 Vitest contract — and it gives the
  // unit spec a router-free signal without forcing it to mount a router.
  (globalThis as Record<string, unknown>).__authNavTarget = '/Login';

  try {
    // The router is imported statically at module top. The cycle with
    // `@/router/routes.ts` (which imports `useAuth`) is resolved by the
    // bundler at call time — `handle401()` runs from the axios response
    // interceptor, after every module has fully initialised, so the
    // binding is live. The try/catch keeps the unit spec working when
    // the router has no mounted history (Vitest environment).
    if (router && typeof router.push === 'function') {
      const currentPath = currentRoute?.path;
      // Preserve the user's location so a future LoginView change can
      // bounce them back after re-auth. The pre-W2 axios interceptor
      // built this from `currentRoute.value.fullPath`; dropping it was
      // a forward-compatibility regression flagged in Copilot review.
      // We only attach `redirect` when the router actually has a route,
      // to avoid sending `redirect=undefined` when handle401() fires
      // before the first navigation (cold boot / pre-mount).
      const currentFullPath = currentRoute?.fullPath;
      if (currentPath !== '/Login') {
        const navigation = router.push({
          path: '/Login',
          query: currentFullPath
            ? { reason: 'session-expired', redirect: currentFullPath }
            : { reason: 'session-expired' },
        });
        openingLogin = true;
        void Promise.resolve(navigation)
          .catch(() => undefined)
          .finally(() => {
            openingLogin = false;
          });
      }
    }
  } catch {
    // No router context (test pre-mount, mount failure): the global
    // hook above is the only signal. SPA guards / E2E specs assert the
    // redirect through the actual page transition.
  }
  return true;
}

// ---------------------------------------------------------------------------
// Public composable
// ---------------------------------------------------------------------------

/**
 * Single entry point. Returns the shared reactive auth state plus typed
 * actions. The refs are stable across calls (module-level singleton); use
 * `useAuth()` freely inside components, guards, or other composables
 * without worrying about duplicate subscriptions.
 */
export function useAuth(): UseAuthReturn {
  // Re-sync on every call so module state can't drift from localStorage
  // after the axios interceptor path. Cheap: two `getItem` + optional
  // `JSON.parse`.
  syncFromStorage();

  return {
    token: tokenRef,
    user: userRef,
    isAuthenticated,
    isExpired,
    login,
    logout,
    refresh,
    handle401,
    syncFromStorage,
    hasRole: (role: string): boolean => {
      const roles = userRef.value?.user_role;
      if (!Array.isArray(roles)) return false;
      return roles[0] === role;
    },
    hasMinRole: (role: string): boolean => {
      const roles = userRef.value?.user_role;
      if (!Array.isArray(roles) || roles.length === 0) return false;
      const required = ROLE_LEVELS[role] ?? Number.POSITIVE_INFINITY;
      const current = ROLE_LEVELS[roles[0]] ?? 0;
      return current >= required;
    },
  };
}

export default useAuth;
