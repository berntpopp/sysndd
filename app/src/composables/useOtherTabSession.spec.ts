// Another tab ends the session, renews it, or signs in as somebody else.
import { mount, type VueWrapper } from '@vue/test-utils';
import { createMemoryHistory, createRouter, type Router } from 'vue-router';
import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { useAuth, type UserPayload } from '@/composables/useAuth';
import { registerUnsavedWork } from '@/composables/useUnsavedWork';
import { markAuthGuard } from '@/router/signInRedirect';
import { endSessionInOtherTab, signInInOtherTab } from '@/test-utils/otherTab';
import { primeAuth } from '@/test-utils/primeAuth';
import { useOtherTabSession } from './useOtherTabSession';

const makeToast = vi.fn();
const shared = vi.hoisted(() => ({ router: undefined as Router | undefined }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));
vi.mock('@/router', () => ({
  default: {
    push: (to: string) => shared.router!.push(to),
    get currentRoute() {
      return shared.router!.currentRoute;
    },
  },
}));

const guard = () => true;
markAuthGuard(guard);
const component = { template: '<div />' };
const keepText = vi.fn();
let wrapper: VueWrapper;
let unregister: () => void;
let me: UserPayload;

async function openPage(path: string) {
  await shared.router!.push(path);
  wrapper = mount(
    {
      template: '<div />',
      setup() {
        useOtherTabSession();
      },
    },
    { global: { plugins: [shared.router!] } }
  );
}
const settle = () => vi.advanceTimersByTimeAsync(600);
const route = () => shared.router!.currentRoute.value;

beforeEach(() => {
  vi.useFakeTimers({ toFake: ['setTimeout', 'clearTimeout'] });
  makeToast.mockReset();
  keepText.mockReset();
  unregister = registerUnsavedWork(keepText);
  me = { ...primeAuth().user, user_id: [1] };
  primeAuth('token-1', me);
  shared.router = createRouter({
    history: createMemoryHistory(),
    routes: [
      { path: '/', component },
      { path: '/Login', name: 'Login', component },
      { path: '/Genes', component },
      { path: '/Review', component, beforeEnter: guard },
    ],
  });
});

afterEach(() => {
  wrapper.unmount();
  unregister();
  useAuth().logout();
  vi.useRealTimers();
});

it('leaves a protected page, keeps its text and says why', async () => {
  await openPage('/Review');
  endSessionInOtherTab();
  await settle();
  expect(keepText).toHaveBeenCalledTimes(1);
  expect(route().path).toBe('/Login');
  expect(route().query.redirect).toBe('/Review');
  expect(makeToast).toHaveBeenCalledExactlyOnceWith(
    expect.stringContaining('session has ended'),
    'Signed out',
    'warning'
  );
});

it('leaves a public page open', async () => {
  await openPage('/Genes');
  endSessionInOtherTab();
  await settle();
  expect(route().path).toBe('/Genes');
  expect(makeToast).not.toHaveBeenCalled();
});

it('stays when the same user renewed the session or signed in again at once', async () => {
  await openPage('/Review');
  signInInOtherTab('token-2', me);
  await settle();
  endSessionInOtherTab();
  signInInOtherTab('token-3', me);
  await settle();
  expect(route().path).toBe('/Review');
  expect(localStorage.getItem('token')).toBe('token-3');
  expect(makeToast).not.toHaveBeenCalled();
});

it.each([true, false])('leaves the page of another user (signed out first: %s)', async (first) => {
  await openPage('/Review');
  if (first) endSessionInOtherTab();
  signInInOtherTab('token-9', { ...me, user_id: [9] });
  await settle();
  expect(keepText).toHaveBeenCalledTimes(1);
  expect(route().path).toBe('/');
  expect(localStorage.getItem('token')).toBe('token-9');
  expect(makeToast).toHaveBeenCalledExactlyOnceWith(expect.any(String), 'User changed', 'warning');
});
