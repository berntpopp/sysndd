// UserView.flow.spec.ts
/**
 * The password form of the profile page against a mocked network: a refused
 * change must not close the form or drop what was typed.
 */
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, shallowMount } from '@vue/test-utils';
import { http, HttpResponse } from 'msw';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';
import useAuth from '@/composables/useAuth';

const { makeToast } = vi.hoisted(() => ({ makeToast: vi.fn() }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));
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
}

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
    makeToast.mockClear();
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
        HttpResponse.json({ error: 'wrong password' }, { status: 409 })
      )
    );
    const { wrapper, view } = mountWithForm();
    await view.changePassword();
    await flushPromises();

    expect(view.pass_change_visible).toBe(true);
    expect(view.newPasswordEntry).toBe('NewPass1!');
    expect(makeToast.mock.calls.map((call) => call[2])).not.toContain('success');
    wrapper.unmount();
  });

  it('closes and clears the form after a saved change', async () => {
    server.use(http.put('/api/user/password/update', () => HttpResponse.json({ message: 'ok' })));
    const { wrapper, view } = mountWithForm();
    await view.changePassword();
    await flushPromises();

    expect(view.pass_change_visible).toBe(false);
    expect(view.newPasswordEntry || '').toBe('');
    expect(makeToast.mock.calls.map((call) => call[2])).toContain('success');
    wrapper.unmount();
  });
});
