import { beforeEach, describe, expect, it, vi } from 'vitest';
import { http, HttpResponse } from 'msw';

vi.mock('@/router', () => ({
  default: {
    push: vi.fn(),
    currentRoute: { value: { path: '/Review', fullPath: '/Review?id=7' } },
  },
}));

import router from '@/router';
import axios from '@/plugins/axios';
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
  beforeEach(() => {
    vi.mocked(router.push).mockClear();
    primeAuth('old-token');
    server.use(http.get('/api/secret', () => HttpResponse.json({}, { status: 401 })));
  });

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
});
