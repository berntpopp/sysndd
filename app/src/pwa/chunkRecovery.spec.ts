import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises } from '@vue/test-utils';
import { createMemoryHistory, createRouter } from 'vue-router';

vi.mock('@/composables/useAuth', () => ({
  useAuth: () => ({
    isAuthenticated: { value: true },
    isExpired: { value: false },
    hasRole: () => true,
  }),
}));

const page = { template: '<div />' };
const assign = vi.fn();
const fetchMock = vi.fn();
let missing: Set<string>;

/** What Vite's import wrapper does when a chunk is gone. */
const chunk = (name: string) => () => {
  if (!missing.has(name)) return Promise.resolve(page);
  const error = new Error(`Failed to fetch dynamically imported module: ${name}`);
  window.dispatchEvent(Object.assign(new Event('vite:preloadError'), { payload: error }));
  return Promise.reject(error);
};

/** A page load: module state is new, session storage is kept. */
async function loadApp() {
  vi.resetModules();
  const recovery = await import('./chunkRecovery');
  const { createAuthGuard } = await import('@/router/guards');
  const router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/', component: page },
      { path: '/Genes', component: chunk('genes') },
      { path: '/About', component: chunk('about') },
      { path: '/broken', component: () => Promise.reject(new Error('not a chunk')) },
      { path: '/Review', component: page, beforeEnter: createAuthGuard(['Reviewer']) },
    ],
  });
  recovery.installChunkRecovery(router);
  const go = async (path: string) => {
    await router.push(path).catch(() => undefined);
    await flushPromises();
  };
  return { ...recovery, router, go };
}

beforeEach(() => {
  missing = new Set();
  sessionStorage.clear();
  assign.mockClear();
  fetchMock.mockReset().mockResolvedValue({ ok: true });
  vi.stubGlobal('fetch', fetchMock);
  vi.stubGlobal('location', { pathname: '/', search: '', hash: '', assign });
});
afterEach(() => vi.unstubAllGlobals());

describe('chunk recovery', () => {
  it('completes a navigation between public pages with one reload from the server', async () => {
    missing.add('genes');
    const app = await loadApp();
    await app.go('/');
    await app.go('/Genes?sort=symbol');
    expect(assign).toHaveBeenCalledExactlyOnceWith('/Genes?sort=symbol&app-refresh=1');
  });

  it('does not reload again when the chunk is still missing afterwards, but asks', async () => {
    missing.add('genes');
    const before = await loadApp();
    await before.go('/');
    await before.go('/Genes');
    assign.mockClear();

    for (let reload = 0; reload < 3; reload += 1) {
      const after = await loadApp();
      await after.go('/Genes');
      expect(after.chunkLoadFailure.value).toEqual({ target: '/Genes' });
    }
    expect(assign).not.toHaveBeenCalled();
  });

  it('does not reload a page again that opened and then failed again', async () => {
    vi.useFakeTimers({ toFake: ['Date'] });
    for (let round = 0; round < 3; round += 1) {
      missing.add('genes');
      const failing = await loadApp();
      await failing.go('/Genes');
      missing.clear();
      const working = await loadApp();
      await working.go('/Genes');
      expect(working.chunkLoadFailure.value).toBeNull();
      await working.go('/');
    }
    expect(assign).toHaveBeenCalledOnce();

    // The next deployment comes much later.
    vi.setSystemTime(Date.now() + 11 * 60 * 1000);
    missing.add('genes');
    await (await loadApp()).go('/Genes');
    expect(assign).toHaveBeenCalledTimes(2);
    vi.useRealTimers();
  });

  it('never reloads a signed-in page by itself: it may hold unsaved input', async () => {
    missing.add('genes');
    const app = await loadApp();
    await app.go('/Review');
    await app.go('/Genes');
    expect(assign).not.toHaveBeenCalled();
    expect(app.router.currentRoute.value.path).toBe('/Review');
    expect(app.chunkLoadFailure.value).toEqual({ target: '/Genes' });

    app.reloadAfterChunkFailure();
    expect(assign).toHaveBeenCalledExactlyOnceWith('/Genes?app-refresh=1');
  });

  it('only asks when part of an open page is missing', async () => {
    missing.add('viewer');
    const app = await loadApp();
    await app.go('/');
    await expect(chunk('viewer')()).rejects.toThrow();
    expect(app.chunkLoadFailure.value).toEqual({ target: '/' });
    expect(assign).not.toHaveBeenCalled();
    app.dismissChunkFailure();
    expect(app.chunkLoadFailure.value).toBeNull();
  });

  it.each([
    ['offline', () => fetchMock.mockRejectedValue(new TypeError('offline'))],
    ['while the server is down', () => fetchMock.mockResolvedValue({ ok: false })],
  ])('does not replace the page with an error page %s', async (_name, arrange) => {
    arrange();
    missing.add('genes');
    const app = await loadApp();
    await app.go('/');
    await app.go('/Genes');
    expect(assign).not.toHaveBeenCalled();
    expect(app.chunkLoadFailure.value).toEqual({ target: '/Genes' });
  });

  it('does not pull a user back who opened another page meanwhile', async () => {
    let answer!: (value: { ok: boolean }) => void;
    fetchMock.mockReturnValue(new Promise((resolve) => (answer = resolve)));
    missing.add('genes');
    const app = await loadApp();
    await app.go('/');
    await app.go('/Genes');
    await app.go('/About');
    answer({ ok: true });
    await flushPromises();
    expect(assign).not.toHaveBeenCalled();
    expect(app.chunkLoadFailure.value).toBeNull();
  });

  it('does not reload when it cannot remember having done so', async () => {
    vi.spyOn(Storage.prototype, 'setItem').mockImplementation(() => {
      throw new Error('blocked');
    });
    missing.add('genes');
    const app = await loadApp();
    await app.go('/Genes');
    expect(assign).not.toHaveBeenCalled();
    vi.restoreAllMocks();
  });

  it('ignores other navigation errors', async () => {
    const app = await loadApp();
    await app.go('/broken');
    expect(assign).not.toHaveBeenCalled();
    expect(app.chunkLoadFailure.value).toBeNull();
  });
});
