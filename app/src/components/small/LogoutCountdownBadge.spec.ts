import { mount } from '@vue/test-utils';
import { ref } from 'vue';
import { createMemoryHistory, createRouter } from 'vue-router';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { createAuthGuard } from '@/router/guards';
import LogoutCountdownBadge from './LogoutCountdownBadge.vue';

const makeToast = vi.fn();
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));

const NOW = 1_800_000_000;
const isAuthenticated = ref(true);
const logout = vi.fn(() => (isAuthenticated.value = false));
vi.mock('@/composables/useAuth', () => ({
  useAuth: () => ({
    isAuthenticated,
    isExpired: ref(false),
    hasRole: () => true,
    user: ref({ exp: [NOW + 301] }),
    logout,
    syncFromStorage: vi.fn(),
  }),
}));

const page = { template: '<div />' };
const mountAt = async (path: string) => {
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/', name: 'Home', component: page },
      { path: '/Genes', component: page },
      { path: '/Login', name: 'Login', component: page },
      { path: '/Review', component: page, beforeEnter: createAuthGuard(['Reviewer']) },
    ],
  });
  await router.push(path);
  const go = vi.spyOn(router, 'go');
  const wrapper = mount(LogoutCountdownBadge, {
    global: { plugins: [router], stubs: { BBadge: true } },
  });
  return { router, go, wrapper };
};

describe('LogoutCountdownBadge', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    isAuthenticated.value = true;
    vi.useFakeTimers({ toFake: ['setInterval', 'clearInterval', 'Date'] });
    vi.setSystemTime(NOW * 1000);
  });
  afterEach(() => vi.useRealTimers());

  it('warns with a toast when the session reaches a warning point', async () => {
    const { wrapper } = await mountAt('/');

    vi.advanceTimersByTime(1000); // 300 s left

    expect(makeToast).toHaveBeenCalledWith(
      expect.stringContaining('5 min'),
      'Session ending soon',
      'warning'
    );
    wrapper.unmount();
  });

  it.each(['/', '/Genes?filter=contains(any,x)'])(
    'signs out at the end of the session but leaves the public page %s open',
    async (path) => {
      const { wrapper, router, go } = await mountAt(path);

      vi.advanceTimersByTime(302_000);
      await vi.waitFor(() => expect(logout).toHaveBeenCalledOnce());

      expect(router.currentRoute.value.fullPath).toBe(path);
      expect(go).not.toHaveBeenCalled();
      expect(makeToast).toHaveBeenLastCalledWith(
        expect.stringContaining('session has ended'),
        'Signed out',
        'warning'
      );
      wrapper.unmount();
    }
  );

  it('asks for a new sign-in on a protected page and remembers that page', async () => {
    const { wrapper, router } = await mountAt('/Review?id=7');

    vi.advanceTimersByTime(302_000);

    await vi.waitFor(() => expect(router.currentRoute.value.name).toBe('Login'));
    expect(router.currentRoute.value.query).toEqual({
      reason: 'session-expired',
      redirect: '/Review?id=7',
    });
    wrapper.unmount();
  });
});
