import { describe, expect, it, vi } from 'vitest';
import { createMemoryHistory, createRouter } from 'vue-router';
import {
  announceSignInRedirect,
  beforeSignInRedirect,
  loginRedirectTarget,
  requiresSignIn,
} from './signInRedirect';
import { routes } from './routes';

// The real one imports the router, which is already being built here.
vi.mock('@/composables/useAuth', () => ({ useAuth: vi.fn() }));

describe('beforeSignInRedirect', () => {
  it('runs every callback, also after one that fails, until it is removed', () => {
    vi.spyOn(console, 'error').mockReturnValue(undefined);
    const store = vi.fn();
    const stopFailing = beforeSignInRedirect(() => {
      throw new Error('storage is full');
    });
    const stop = beforeSignInRedirect(store);

    announceSignInRedirect();
    stop();
    stopFailing();
    announceSignInRedirect();

    expect(store).toHaveBeenCalledOnce();
    vi.restoreAllMocks();
  });
});

describe('loginRedirectTarget', () => {
  it('returns the remembered page with its query and hash', () => {
    expect(loginRedirectTarget('/Review?filter=contains(any,a%26b)#top')).toBe(
      '/Review?filter=contains(any,a%26b)#top'
    );
    expect(loginRedirectTarget(['/User', '/Other'])).toBe('/User');
  });

  it.each([
    undefined,
    null,
    '',
    'https://evil.example/',
    '//evil.example/x',
    '/\\evil.example',
    '/\t/evil.example',
    'javascript:alert(1)',
    '/Login',
    '/Login?redirect=/Login',
    'http://[',
    '//[',
  ])('ignores %j', (redirect) => {
    expect(loginRedirectTarget(redirect)).toBe('/');
  });
});

describe('requiresSignIn', () => {
  vi.stubGlobal('scrollTo', vi.fn());
  const router = createRouter({ history: createMemoryHistory(), routes });

  it.each([
    ['/Review', true],
    ['/ManageUser', true],
    ['/', false],
    ['/Genes', false],
    // has a guard, but only for its parameters
    ['/Panels/All/All', false],
  ])('%s: %s', (path, expected) => {
    expect(requiresSignIn(router.resolve(path))).toBe(expected);
  });
});
