// PasswordResetView.spec.ts
/**
 * v11.0 closeout F2e — Exception E2 characterisation.
 *
 * The closeout spec §3.4 enumerates two flows that LEGITIMATELY construct
 * their own `Authorization: Bearer` header instead of going through the
 * apiClient interceptor. This file pins down the **PasswordResetView
 * route-param JWT (E2)** in executable form.
 *
 * Why E2 is a sanctioned exception
 * --------------------------------
 * The password-reset flow is initiated by an email link of the form:
 *
 *     https://sysndd.example.org/PasswordReset/<reset-jwt>
 *
 * The `<reset-jwt>` lands in `$route.params.request_jwt`. It is a one-shot
 * credential (not a session token) issued by the backend to authorise ONE
 * password change and nothing else. Storing it in `localStorage.token`
 * would be an error — it would masquerade as a session and fail every
 * role/expiry check downstream, and it would survive after the password
 * change, creating a ghost-session attack surface.
 *
 * So PasswordResetView.vue attaches `Authorization: Bearer
 * ${this.$route.params.request_jwt}` to the single POST
 * /api/user/password/reset/change call via an explicit per-request header.
 * The apiClient interceptor (post-Copilot-review) yields to any explicit
 * per-call `Authorization`, so this works at runtime without ever
 * creating a session.
 *
 * Why this spec exists
 * --------------------
 * The E2 contract has three critical invariants:
 *
 *   1. The Bearer on the password-change POST is `$route.params.request_jwt`
 *      — a route-param read, never a storage read. A refactor that "caches"
 *      the JWT in localStorage.token would silently break this. (Case 1)
 *
 *   2. `localStorage.token` and `localStorage.user` are null throughout the
 *      flow. Password reset must NOT create a session. Any future code path
 *      that calls `useAuth().login(...)` from this view would fail this
 *      assertion — `login()` writes both keys, so non-null after the flow
 *      means a session was created. Case 2 is the authoritative guard
 *      against session creation. (Case 2)
 *
 *   3. No `useAuth()` wrapper obtained inside this spec has its `login`
 *      called. PasswordResetView.vue today does not import `useAuth` at
 *      all, so Case 3 holds vacuously and is a regression guard against
 *      anyone later wiring `useAuth` into this view. Note: because
 *      `useAuth()` returns a fresh object literal per call (while the
 *      underlying refs are singletons), a future view that imports and
 *      calls `useAuth()` on its own wrapper would NOT route through this
 *      spec's spy — Case 2's localStorage invariant is the load-bearing
 *      check for session creation. Case 3 exists as a cheap, narrow guard
 *      that catches "the view now holds a wrapper whose login this spec
 *      can see" regressions, and as a readable contract assertion.
 *
 * See `.planning/superpowers/specs/2026-04-14-v11.0-closeout-design.md` §3.4
 * for the full exception policy; `.planning/_archive/legacy-plans/v11.0/closeout.md` §3 F2e for the
 * task-level brief.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { http, HttpResponse } from 'msw';

import { server } from '@/test-utils/mocks/server';
import useAuth from '@/composables/useAuth';

// ---------------------------------------------------------------------------
// Module mocks
// ---------------------------------------------------------------------------

// Axios plugin imports `@/router`; replace with a stub so the 401
// interceptor's `router.push(...)` doesn't blow up if the backend returns
// 401 on an expired reset JWT.
vi.mock('@/router', () => ({
  default: {
    push: vi.fn(),
    currentRoute: { value: { fullPath: '/PasswordReset' } },
  },
}));

vi.mock('@unhead/vue', () => ({
  useHead: vi.fn(),
}));

const { makeToast } = vi.hoisted(() => ({ makeToast: vi.fn() }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));

// Import AFTER the `@/router` mock so the axios plugin picks it up.
import axios from '@/plugins/axios';
import PasswordResetView from '@/views/PasswordResetView.vue';

// ---------------------------------------------------------------------------
// Fixtures
// ---------------------------------------------------------------------------

const ROUTE_JWT = 'ROUTE_JWT';

const envBag = import.meta.env as unknown as Record<string, string>;
const originalViteApiUrl = envBag.VITE_API_URL;

// ---------------------------------------------------------------------------
// Mount helper
// ---------------------------------------------------------------------------

/**
 * Mount PasswordResetView with a mocked `$route` carrying a reset JWT.
 * We stub `$router` too so the post-change redirect doesn't navigate to
 * a route that isn't registered in the test environment.
 */
const mountResetView = (routeJwt: string = ROUTE_JWT, push = vi.fn()): VueWrapper => {
  return mount(PasswordResetView, {
    global: {
      mocks: {
        axios,
        $route: {
          params: { request_jwt: routeJwt },
        },
        $router: { push },
      },
      stubs: {
        BContainer: { template: '<div><slot /></div>' },
        BRow: { template: '<div><slot /></div>' },
        BCol: { template: '<div><slot /></div>' },
        BCard: {
          template: '<div><slot name="header" /><slot /></div>',
        },
        BCardText: { template: '<div><slot /></div>' },
        BForm: { template: '<form><slot /></form>' },
        BFormGroup: { template: '<div><slot /></div>' },
        BFormInput: {
          props: ['modelValue', 'placeholder', 'type', 'state'],
          template: '<input />',
        },
        BFormInvalidFeedback: { template: '<div><slot /></div>' },
        BButton: { template: '<button><slot /></button>' },
        BSpinner: { template: '<div role="status" />' },
      },
    },
  });
};

/**
 * Narrow view-model shape so TypeScript lets us poke the Options API methods
 * directly via `wrapper.vm`. PasswordResetView uses data-bound `v-model`
 * fields; setting them through `wrapper.vm.newPasswordEntry = '...'` drives
 * the reactive state without synthesising keyboard events on stubbed inputs.
 */
interface PasswordResetViewVm {
  newPasswordEntry: string;
  newPasswordRepeat: string;
  emailEntry: string;
  showChangeContainer: boolean;
  showRequestContainer: boolean;
  passwordError?: string;
  repeatPasswordError?: string;
  onPasswordChange: () => void;
  doPasswordChange: () => Promise<void>;
  requestPasswordReset: () => Promise<void>;
}

const vm = (wrapper: VueWrapper): PasswordResetViewVm =>
  wrapper.vm as unknown as PasswordResetViewVm;

// ---------------------------------------------------------------------------
// Test suite
// ---------------------------------------------------------------------------

describe('PasswordResetView — closeout exception E2 (route-param Bearer)', () => {
  beforeEach(() => {
    envBag.VITE_API_URL = '';
    // Ensure no prior session leaks in — the E2 contract is that
    // localStorage is null throughout; a stale login would falsify that.
    useAuth().logout();
    localStorage.clear();
  });

  afterEach(() => {
    if (originalViteApiUrl === undefined) {
      delete envBag.VITE_API_URL;
    } else {
      envBag.VITE_API_URL = originalViteApiUrl;
    }
    useAuth().logout();
    localStorage.clear();
  });

  // -------------------------------------------------------------------------
  // Case 1: outbound POST carries Bearer of `$route.params.request_jwt`.
  // -------------------------------------------------------------------------

  it('E2 route-param: outbound POST carries Bearer of $route.params.request_jwt', async () => {
    let capturedAuth: string | null = null;
    server.use(
      http.post('/api/user/password/reset/change', ({ request }) => {
        capturedAuth = request.headers.get('authorization');
        return HttpResponse.json({ status: 'ok' });
      })
    );

    const wrapper = mountResetView();
    const view = vm(wrapper);
    view.newPasswordEntry = 'newpassword123';
    view.newPasswordRepeat = 'newpassword123';

    // Drive the reset directly; form submit would pull in vee-validate
    // timing that is not part of the E2 contract.
    await view.doPasswordChange();
    await flushPromises();

    // E2 contract: the Bearer comes from the route param, full-stop.
    expect(capturedAuth).toBe(`Bearer ${ROUTE_JWT}`);
    // Doubly nail the "not session" part: the session token, if one
    // existed, would be a completely different string; this rules out any
    // future code path that ever sneaks a session Bearer onto this call.
    expect(capturedAuth).not.toBe('Bearer undefined');
    expect(capturedAuth).not.toBe('Bearer null');
  });

  // -------------------------------------------------------------------------
  // Case 2: localStorage.token is null throughout the flow.
  // -------------------------------------------------------------------------

  it('E2 route-param: localStorage.getItem("token") is null throughout the reset flow', async () => {
    // Before: clean storage (beforeEach guaranteed it).
    expect(localStorage.getItem('token')).toBeNull();
    expect(localStorage.getItem('user')).toBeNull();

    let storageDuringRequest: { token: string | null; user: string | null } | null = null;
    server.use(
      http.post('/api/user/password/reset/change', () => {
        // During: neither key may materialise mid-flow. If a future code
        // path ever called `localStorage.setItem('token', routeJwt)` to
        // "make apiClient work", this resolver would catch it.
        storageDuringRequest = {
          token: localStorage.getItem('token'),
          user: localStorage.getItem('user'),
        };
        return HttpResponse.json({ status: 'ok' });
      })
    );

    const wrapper = mountResetView();
    const view = vm(wrapper);
    view.newPasswordEntry = 'newpassword123';
    view.newPasswordRepeat = 'newpassword123';

    await view.doPasswordChange();
    await flushPromises();

    expect(storageDuringRequest).toEqual({ token: null, user: null });

    // After: still nothing persisted. A successful password reset does
    // NOT log the user in; they must go to /Login and authenticate
    // normally with the new password.
    expect(localStorage.getItem('token')).toBeNull();
    expect(localStorage.getItem('user')).toBeNull();
  });

  // -------------------------------------------------------------------------
  // Case 3: useAuth() is never invoked from this view.
  // -------------------------------------------------------------------------

  it("E2 route-param: no direct login() runs against this spec's useAuth() wrapper", async () => {
    // `useAuth()` returns a fresh object literal each call with `.login`
    // pointing at the module-level function. Spying on `authInstance.login`
    // only intercepts calls routed through this exact wrapper. Today
    // PasswordResetView.vue does not import `useAuth` at all, so the spy
    // holds vacuously — this test is a narrow regression guard against
    // "the view now stashes a wrapper visible to this spec and calls
    // login() on it." The authoritative session-creation guard is Case 2
    // (login() writes localStorage.token + user, both of which must stay
    // null through the flow).
    const authInstance = useAuth();
    const loginSpy = vi.spyOn(authInstance, 'login');

    server.use(
      http.post('/api/user/password/reset/change', () => HttpResponse.json({ status: 'ok' }))
    );

    const wrapper = mountResetView();
    const view = vm(wrapper);
    view.newPasswordEntry = 'newpassword123';
    view.newPasswordRepeat = 'newpassword123';

    await view.doPasswordChange();
    await flushPromises();

    // E2 contract: no session creation, ever.
    expect(loginSpy).not.toHaveBeenCalled();

    loginSpy.mockRestore();
  });

  describe('outcome of a request', () => {
    const toastTypes = () => makeToast.mock.calls.map((call) => call[2]);

    beforeEach(() => {
      makeToast.mockClear();
      vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
    });
    afterEach(() => {
      vi.useRealTimers();
    });

    it('keeps the entered password and stays on the page when the change fails', async () => {
      server.use(
        http.post('/api/user/password/reset/change', () =>
          HttpResponse.json({ error: 'nope' }, { status: 500 })
        )
      );
      const push = vi.fn();
      const view = vm(mountResetView(ROUTE_JWT, push));
      view.newPasswordEntry = 'Newpassword1!';
      view.newPasswordRepeat = 'Newpassword1!';
      await view.doPasswordChange();
      vi.runAllTimers();

      expect(view.newPasswordEntry).toBe('Newpassword1!');
      expect(push).not.toHaveBeenCalled();
      expect(toastTypes()).toEqual(['danger']);
    });

    it('confirms a changed password before leaving the page', async () => {
      server.use(
        http.post('/api/user/password/reset/change', () => HttpResponse.json({ status: 'ok' }))
      );
      const push = vi.fn();
      const view = vm(mountResetView(ROUTE_JWT, push));
      view.newPasswordEntry = 'Newpassword1!';
      view.newPasswordRepeat = 'Newpassword1!';
      await view.doPasswordChange();
      vi.runAllTimers();

      expect(toastTypes()).toEqual(['success']);
      expect(push).toHaveBeenCalledWith('/');
    });

    it('keeps the address and stays on the page when the link request fails', async () => {
      server.use(
        http.post('/api/user/password/reset/request', () =>
          HttpResponse.json({ error: 'nope' }, { status: 500 })
        )
      );
      const push = vi.fn();
      const view = vm(mountResetView(ROUTE_JWT, push)) as unknown as {
        emailEntry: string;
        requestPasswordReset: () => Promise<void>;
      };
      view.emailEntry = 'name@example.org';
      await view.requestPasswordReset();
      vi.runAllTimers();

      expect(view.emailEntry).toBe('name@example.org');
      expect(push).not.toHaveBeenCalled();
      expect(toastTypes()).toEqual(['danger']);
    });
  });

  it('rejects a new password the server would refuse for lacking complexity', async () => {
    const wrapper = mountResetView();
    vm(wrapper).newPasswordEntry = 'abcdefgh';
    await flushPromises();
    await new Promise((resolve) => setTimeout(resolve, 0));
    await flushPromises();

    const { passwordError } = wrapper.vm as unknown as { passwordError?: string };
    expect(passwordError).toMatch(/uppercase/);
  });

  it('decodes Base64URL reset JWTs containing "-" and "_" without padding', async () => {
    // Construct a payload whose Base64URL encoding is guaranteed to contain '-' and '_'
    // and omits trailing '=' padding.
    const exp = Math.floor(Date.now() / 1000) + 3600;
    const payloadJson = JSON.stringify({ exp, sub: '>>>???' });
    const base64UrlPayload = btoa(payloadJson)
      .replace(/\+/g, '-')
      .replace(/\//g, '_')
      .replace(/=+$/, '');
    expect(base64UrlPayload).toMatch(/[-_]/);
    const jwt = `eyJhbGciOiJIUzI1NiJ9.${base64UrlPayload}.sig`;

    const wrapper = mountResetView(jwt);
    await flushPromises();

    const view = vm(wrapper);
    expect(view.showChangeContainer).toBe(true);
    expect(view.showRequestContainer).toBe(false);
  });

  it('validates password confirmation and min:8 length on form submit', async () => {
    let postCalls = 0;
    server.use(
      http.post('/api/user/password/reset/change', () => {
        postCalls += 1;
        return HttpResponse.json({ status: 'ok' });
      })
    );

    const wrapper = mountResetView();
    const view = vm(wrapper);

    // Mismatched repeat password must block submission.
    view.newPasswordEntry = 'ValidPass1!';
    view.newPasswordRepeat = 'Different1!';
    view.onPasswordChange();
    await flushPromises();
    await new Promise((resolve) => setTimeout(resolve, 0));
    await flushPromises();
    expect(postCalls).toBe(0);

    // 7-char password (< min:8) must also block submission.
    view.newPasswordEntry = 'Short1!';
    view.newPasswordRepeat = 'Short1!';
    view.onPasswordChange();
    await flushPromises();
    await new Promise((resolve) => setTimeout(resolve, 0));
    await flushPromises();
    expect(postCalls).toBe(0);

    // Matching valid 8+ char complex password submits once.
    view.newPasswordEntry = 'ValidPass1!';
    view.newPasswordRepeat = 'ValidPass1!';
    view.onPasswordChange();
    await flushPromises();
    await new Promise((resolve) => setTimeout(resolve, 0));
    await flushPromises();
    expect(postCalls).toBe(1);
  });

  it('handles 401 expired reset token inline without triggering session-expired redirect', async () => {
    const router = (await import('@/router')).default;
    vi.mocked(router.push).mockClear();
    makeToast.mockClear();

    server.use(
      http.post('/api/user/password/reset/change', () =>
        HttpResponse.json({ detail: 'Reset link expired.' }, { status: 401 })
      )
    );

    const push = vi.fn();
    const view = vm(mountResetView(ROUTE_JWT, push));
    view.newPasswordEntry = 'ValidPass1!';
    view.newPasswordRepeat = 'ValidPass1!';
    await view.doPasswordChange();
    await flushPromises();

    expect(router.push).not.toHaveBeenCalled();
    expect(push).not.toHaveBeenCalled();
    expect(makeToast).toHaveBeenCalledWith(expect.anything(), 'Error', 'danger');
  });
});

describe('PasswordResetView — request form layout', () => {
  it('labels the email field, has a page heading and links back to sign in', async () => {
    const wrapper = mount(PasswordResetView, {
      global: {
        mocks: { $route: { params: {} }, $router: { push: vi.fn() } },
        stubs: {
          BFormGroup: {
            props: ['label', 'labelFor'],
            template: '<div><label :for="labelFor">{{ label }}</label><slot /></div>',
          },
          BFormInput: { props: ['id', 'state'], template: '<input :id="id" />' },
          BFormInvalidFeedback: { template: '<div><slot /></div>' },
          BButton: { template: '<button><slot /></button>' },
          BLink: { props: ['to'], template: '<a :href="to"><slot /></a>' },
          BSpinner: { template: '<div role="status" />' },
        },
      },
    });
    await flushPromises();

    expect(wrapper.get('h1').text()).toBe('Reset password');
    const label = wrapper.get('label[for="reset-email"]');
    expect(label.text()).toBe('Email address');
    expect(wrapper.find('input#reset-email').exists()).toBe(true);
    const back = wrapper.findAll('a').find((a) => a.text() === 'Back to sign in');
    expect(back?.attributes('href')).toBe('/Login');
  });
});
