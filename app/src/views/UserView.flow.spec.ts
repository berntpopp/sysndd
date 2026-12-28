// UserView.flow.spec.ts
/**
 * The forms of the profile page against a mocked network: a refused change must
 * not close the form or drop what was typed, and the reason has to be shown.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, shallowMount } from '@vue/test-utils';
import { http, HttpResponse } from 'msw';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';
import useAuth from '@/composables/useAuth';

// Only the display is mocked, so the reason passes through the real `useToast`.
const { showToast } = vi.hoisted(() => ({ showToast: vi.fn() }));
vi.mock('bootstrap-vue-next', async (importOriginal) => ({
  ...(await importOriginal<typeof import('bootstrap-vue-next')>()),
  useToast: () => ({ create: showToast }),
}));
vi.mock('@/router', () => ({
  default: { push: vi.fn(), currentRoute: { value: { fullPath: '/User' } } },
}));
vi.mock('@unhead/vue', () => ({ useHead: vi.fn() }));

import UserView from '@/views/UserView.vue';

interface UserViewVm {
  user: {
    active_reviews?: number;
    active_status?: number;
    email: string[];
    exp: number[];
  };
  time_to_logout: number;
  formatTimeRemaining: string;
  currentPassword: string;
  newPasswordEntry: string;
  newPasswordRepeat: string;
  pass_change_visible: boolean;
  changePassword: () => Promise<void>;
  refreshWithJWT: () => Promise<void>;
  updateDiffs: () => void;
  isEditingProfile: boolean;
  editForm: { email: string; orcid: string };
  saveProfile: () => Promise<void>;
}

const toasts = () =>
  showToast.mock.calls.map(([toast]) => ({ body: toast.body, variant: toast.variant }));

function mountWithForm() {
  const wrapper = shallowMount(UserView);
  const view = wrapper.vm as unknown as UserViewVm;
  view.pass_change_visible = true;
  view.currentPassword = 'OldPass1!';
  view.newPasswordEntry = 'NewPass1!';
  view.newPasswordRepeat = 'NewPass1!';
  return { wrapper, view };
}

describe('UserView password change', () => {
  beforeEach(() => {
    vi.stubEnv('VITE_API_URL', '');
    primeAuth('user-view-token');
    showToast.mockClear();
    server.use(
      http.get('/api/user/:id/contributions', () =>
        HttpResponse.json({ active_reviews: [0], active_status: [0] })
      )
    );
  });
  afterEach(() => {
    useAuth().logout();
    vi.unstubAllEnvs();
  });

  it('keeps the form and its input when the server refuses the change', async () => {
    server.use(
      http.put('/api/user/password/update', () =>
        HttpResponse.json({ error: ['Password input problem.'] }, { status: 409 })
      )
    );
    const { wrapper, view } = mountWithForm();
    await view.changePassword();
    await flushPromises();

    expect(view.pass_change_visible).toBe(true);
    expect(view.newPasswordEntry).toBe('NewPass1!');
    expect(toasts()).toEqual([{ body: 'Password input problem.', variant: 'danger' }]);
    wrapper.unmount();
  });

  it.each([
    ['a Plumber error', { error: ['Email address is already in use by another account.'] }],
    [
      'problem+json',
      { title: 'Conflict', detail: 'Email address is already in use by another account.' },
    ],
  ])('shows the reason when the profile is refused with %s', async (_shape, answer) => {
    server.use(http.put('/api/user/profile', () => HttpResponse.json(answer, { status: 409 })));
    const { wrapper, view } = mountWithForm();
    view.isEditingProfile = true;
    view.editForm = { email: 'taken@example.org', orcid: '' };
    await view.saveProfile();
    await flushPromises();

    expect(toasts()).toEqual([
      { body: 'Email address is already in use by another account.', variant: 'danger' },
    ]);
    expect(view.isEditingProfile).toBe(true);
    wrapper.unmount();
  });

  it('closes and clears the form after a saved change', async () => {
    server.use(http.put('/api/user/password/update', () => HttpResponse.json({ message: 'ok' })));
    const { wrapper, view } = mountWithForm();
    await view.changePassword();
    await flushPromises();

    expect(view.pass_change_visible).toBe(false);
    expect(view.newPasswordEntry || '').toBe('');
    expect(toasts().map((toast) => toast.variant)).toContain('success');
    wrapper.unmount();
  });

  it('preserves active contribution counts on session refresh and clamps expired countdown at 0', async () => {
    const freshExp = Math.floor(Date.now() / 1000) + 3600;
    server.use(
      http.get('/api/user/:id/contributions', () =>
        HttpResponse.json({ active_reviews: [7], active_status: [4] })
      ),
      http.get('/api/auth/refresh', () => HttpResponse.json(['refreshed-token'])),
      http.get('/api/auth/signin', () =>
        HttpResponse.json({
          user_id: [1],
          user_name: ['curator'],
          email: ['curator@example.org'],
          user_role: ['Curator'],
          user_created: ['2025-01-01'],
          abbreviation: ['CU'],
          orcid: [''],
          exp: [freshExp],
        })
      )
    );

    const wrapper = shallowMount(UserView);
    const view = wrapper.vm as unknown as UserViewVm;
    await flushPromises();
    await vi.waitFor(() => expect(view.user.active_reviews).toBe(7));
    expect(view.user.active_status).toBe(4);

    await view.refreshWithJWT();
    await flushPromises();
    expect(view.user.active_reviews).toBe(7);
    expect(view.user.active_status).toBe(4);

    // Expired session clamps to 0 instead of rendering negative minutes/seconds.
    const auth = useAuth();
    auth.login('expired-token', { ...auth.user.value!, exp: [Math.floor(Date.now() / 1000) - 90] });
    view.updateDiffs();
    expect(view.time_to_logout).toBe(0);
    expect(view.formatTimeRemaining).toBe('0m 0s');
    wrapper.unmount();
  });
});
