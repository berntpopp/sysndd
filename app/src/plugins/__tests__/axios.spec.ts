import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { http, HttpResponse } from 'msw';

vi.mock('@/router', async () => {
  const { createMemoryHistory, createRouter } = await import('vue-router');
  const { markAuthGuard } = await import('@/router/signInRedirect');
  const component = { template: '<div />' };
  const beforeEnter = () => true;
  markAuthGuard(beforeEnter);
  return {
    default: createRouter({
      history: createMemoryHistory(),
      routes: [
        { path: '/Genes', component },
        { path: '/Login', component },
        { path: '/Review', component, beforeEnter },
      ],
    }),
  };
});

import router from '@/router';
import axios from '@/plugins/axios';
import { beforeSignInRedirect } from '@/router/signInRedirect';
import { useAuth } from '@/composables/useAuth';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';

const isHandled = (error: unknown) => (error as { __handled401?: boolean }).__handled401 === true;
const failure = (request: Promise<unknown>) =>
  request.then(
    () => undefined,
    (error) => error
  );

describe('401 responses', () => {
  beforeEach(async () => {
    await router.push('/Review?id=7');
    vi.spyOn(router, 'push');
    primeAuth('old-token');
    server.use(http.get('/api/secret', () => HttpResponse.json({}, { status: 401 })));
  });

  afterEach(() => vi.restoreAllMocks());

  /** What this tab sees when the user signs out in another one. */
  const signOutInOtherTab = () => {
    localStorage.clear();
    window.dispatchEvent(new StorageEvent('storage', { key: null }));
  };

  it('marks every failed request of a burst as handled and navigates once', async () => {
    const errors = await Promise.all(
      [1, 2, 3].map((id) => failure(axios.get('/api/secret', { params: { id } })))
    );

    expect(errors.map(isHandled)).toEqual([true, true, true]);
    expect(router.push).toHaveBeenCalledOnce();
    expect(useAuth().isAuthenticated.value).toBe(false);
  });

  it('leaves the error to a caller that asked for it', async () => {
    const error = await failure(axios.get('/api/secret', { skipAuthRedirect: true }));
    expect(isHandled(error)).toBe(false);
    expect(axios.isAxiosError(error)).toBe(true);
    expect(useAuth().isAuthenticated.value).toBe(true);
  });

  it('keeps a session whose token was renewed while the request was under way', async () => {
    server.use(
      http.get('/api/secret', () => {
        primeAuth('new-token');
        return HttpResponse.json({}, { status: 401 });
      })
    );
    const error = await failure(axios.get('/api/secret'));
    expect(isHandled(error)).toBe(false);
    expect(useAuth().token.value).toBe('new-token');
    expect(router.push).not.toHaveBeenCalled();
  });

  it('asks for a new sign-in when another tab signed out of a protected page', async () => {
    signOutInOtherTab();

    const errors = await Promise.all([1, 2].map(() => failure(axios.get('/api/secret'))));

    expect(errors.map(isHandled)).toEqual([true, true]);
    await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/Login'));
    expect(router.currentRoute.value.query).toEqual({
      reason: 'session-expired',
      redirect: '/Review?id=7',
    });
    expect(router.push).toHaveBeenCalledOnce();
  });

  it('lets a public page show the error when another tab signed out', async () => {
    await router.push('/Genes');
    vi.mocked(router.push).mockClear();
    signOutInOtherTab();

    const error = await failure(axios.get('/api/secret'));

    expect(isHandled(error)).toBe(false);
    expect(axios.isAxiosError(error)).toBe(true);
    expect(router.push).not.toHaveBeenCalled();
  });

  it('marks a burst on a public page as handled, too', async () => {
    await router.push('/Genes');
    vi.mocked(router.push).mockClear();
    const errors = await Promise.all([1, 2].map(() => failure(axios.get('/api/secret'))));
    expect(errors.map(isHandled)).toEqual([true, true]);
    expect(router.push).toHaveBeenCalledOnce();
  });

  it('tells open editors first, while the session and the page are still there', async () => {
    const seen: unknown[] = [];
    const stop = beforeSignInRedirect(() =>
      seen.push(useAuth().user.value?.user_name, router.currentRoute.value.path)
    );

    await failure(axios.get('/api/secret'));
    await vi.waitFor(() => expect(router.currentRoute.value.path).toBe('/Login'));
    stop();

    expect(seen).toEqual([['test-admin'], '/Review']);
  });
});
