import axios, { type InternalAxiosRequestConfig } from 'axios';

declare module 'axios' {
  interface AxiosRequestConfig {
    skipAuthRedirect?: boolean;
  }
}

// Configure axios defaults
axios.defaults.baseURL = import.meta.env.VITE_BASE_URL || '';

// v11.0 closeout F1: the init-time `localStorage.getItem('token')` →
// `axios.defaults.headers.common.Authorization` seeding has been removed.
// The `apiClient` request interceptor (`@/api/client`) is now the single
// injection point for the Bearer header; it reads `useAuth().token.value`
// on every outbound call, so there is nothing to seed here.

// This interceptor does not touch `localStorage` or the router itself.
// `useAuth().handle401()` is the single owner of logout cleanup (clears storage
// and reactive refs, navigates to `/Login`). It is idempotent, so parallel
// requests that all fail with 401 navigate once.

/** True when the request carried a token that has been replaced since it was sent. */
function usedReplacedToken(config: InternalAxiosRequestConfig | undefined, token: string | null) {
  const sent = config?.headers?.Authorization;
  return typeof sent === 'string' && token !== null && sent !== `Bearer ${token}`;
}

// Response interceptor: centralized 401 handling
axios.interceptors.response.use(
  (response) => response,
  async (error) => {
    if (error.response?.status !== 401 || error.config?.skipAuthRedirect === true) {
      return Promise.reject(error);
    }

    // Lazy import to avoid a module-load cycle: this plugin is imported
    // by `@/composables/useAuth` for its initialisation side effects, so
    // `useAuth` cannot be a top-level import here without re-entering
    // the cycle before module bindings are stable. By the time a 401
    // response arrives, every module is fully initialised, and the
    // dynamic import resolves the singleton synchronously from the
    // bundle cache.
    const { useAuth } = await import('@/composables/useAuth');
    const auth = useAuth();
    // A late answer to a request from before a token refresh or a new sign-in
    // must not end the current session.
    if (usedReplacedToken(error.config, auth.token.value)) {
      return Promise.reject(error);
    }
    // No session and none needed here: nobody is redirected, so the caller has to
    // show the error.
    if (!auth.handle401()) {
      return Promise.reject(error);
    }

    // Mark every such failure as handled, not only the first: each caller has its
    // own .catch(), and `makeToast` skips the tagged ones. Rejecting keeps
    // .finally() cleanup running. See `isApiError()` in `@/api/client.ts`.
    const handled = new Error('Redirecting to login');
    (handled as Error & { __handled401: boolean }).__handled401 = true;
    return Promise.reject(handled);
  }
);

export default axios;
