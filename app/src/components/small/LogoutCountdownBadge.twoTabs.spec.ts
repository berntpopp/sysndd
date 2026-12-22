// Two tabs share one session through localStorage. This tab stays idle while the
// other one renews or ends the session.
import { mount, type VueWrapper } from '@vue/test-utils';
import { createMemoryHistory, createRouter, type Router } from 'vue-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { useAuth, type UserPayload } from '@/composables/useAuth';
import { beforeSignInRedirect, markAuthGuard } from '@/router/signInRedirect';
import { primeAuth } from '@/test-utils/primeAuth';
import LogoutCountdownBadge from './LogoutCountdownBadge.vue';

const makeToast = vi.fn();
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));
vi.mock('@/router', () => ({ default: undefined }));

const NOW = 1_800_000_000;
const userUntil = (exp: number): UserPayload => ({
  user_id: [1],
  user_name: ['test-admin'],
  email: ['test@sysndd.local'],
  user_role: ['Reviewer'],
  user_created: ['2024-01-01'],
  abbreviation: ['TA'],
  orcid: [''],
  exp: [exp],
});
const guard = () => true;
markAuthGuard(guard);

// Read from here in the tests: every call of useAuth() reads the storage again.
const auth = useAuth();
let router: Router;
let wrapper: VueWrapper;

beforeEach(async () => {
  makeToast.mockReset();
  vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] });
  vi.setSystemTime(NOW * 1000);
  primeAuth('old-token', userUntil(NOW + 100));
  const component = { template: '<div />' };
  router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/Login', name: 'Login', component },
      { path: '/Review', component, beforeEnter: guard },
    ],
  });
  await router.push('/Review');
  wrapper = mount(LogoutCountdownBadge, {
    global: { plugins: [router], stubs: { BBadge: true } },
  });
});

afterEach(() => {
  wrapper.unmount();
  auth.logout();
  vi.useRealTimers();
});

function renewInOtherTab() {
  localStorage.setItem('token', 'new-token');
  localStorage.setItem('user', JSON.stringify(userUntil(NOW + 5000)));
}

describe('a session shared by two tabs', () => {
  it.each([
    ['before', true],
    ['without', false],
  ])('stays open when the other tab renewed it, %s a storage event', (_name, withEvent) => {
    renewInOtherTab();
    if (withEvent) {
      window.dispatchEvent(new StorageEvent('storage', { key: 'token' }));
      expect(auth.token.value).toBe('new-token');
    }

    vi.advanceTimersByTime(102_000);

    expect(localStorage.getItem('token')).toBe('new-token');
    expect(auth.token.value).toBe('new-token');
    expect(router.currentRoute.value.path).toBe('/Review');
    expect(makeToast).not.toHaveBeenCalledWith(expect.anything(), 'Signed out', 'warning');
  });

  it('follows a sign-out and does not delete a half-written new session', () => {
    localStorage.removeItem('user');
    window.dispatchEvent(new StorageEvent('storage', { key: 'user' }));
    expect(auth.isAuthenticated.value).toBe(false);

    localStorage.setItem('token', 'new-token');
    window.dispatchEvent(new StorageEvent('storage', { key: 'token' }));
    expect(localStorage.getItem('token')).toBe('new-token');

    renewInOtherTab();
    window.dispatchEvent(new StorageEvent('storage', { key: 'user' }));
    expect(auth.isAuthenticated.value).toBe(true);
  });

  it('tells open editors before an unrenewed session ends', async () => {
    const seen: unknown[] = [];
    const stop = beforeSignInRedirect(() => seen.push(auth.user.value?.user_name));

    vi.advanceTimersByTime(102_000);
    await vi.waitFor(() => expect(router.currentRoute.value.name).toBe('Login'));
    stop();

    expect(seen).toEqual([['test-admin']]);
  });
});
