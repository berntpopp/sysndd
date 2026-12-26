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
  currentPassword: string;
  newPasswordEntry: string;
  newPasswordRepeat: string;
  pass_change_visible: boolean;
  changePassword: () => Promise<void>;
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
});
