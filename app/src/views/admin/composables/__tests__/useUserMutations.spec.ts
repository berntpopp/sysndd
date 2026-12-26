// app/src/views/admin/composables/__tests__/useUserMutations.spec.ts
/**
 * Unit tests for `useUserMutations` — the single-user CRUD composable
 * extracted from `ManageUser.vue` during W1 of v11.2 monolith-cleanup.
 */

import { describe, it, expect, beforeEach, vi } from 'vitest';
import { flushPromises } from '@vue/test-utils';

vi.mock('axios', () => {
  const axiosMock = {
    get: vi.fn(),
    post: vi.fn(),
    put: vi.fn(),
    delete: vi.fn(),
    defaults: { baseURL: '', headers: { common: {} } },
    interceptors: {
      request: { use: vi.fn(), _cb: null },
      response: { use: vi.fn() },
    },
    isAxiosError: (err: unknown): boolean =>
      typeof err === 'object' && err !== null && 'isAxiosError' in err,
  };
  return {
    default: axiosMock,
    ...axiosMock,
    AxiosHeaders: class {
      private store = new Map<string, string>();
      has(key: string): boolean {
        return this.store.has(key.toLowerCase());
      }
      get(key: string): string | null {
        return this.store.get(key.toLowerCase()) ?? null;
      }
      set(key: string, value: string): this {
        this.store.set(key.toLowerCase(), value);
        return this;
      }
    },
    AxiosError: Error,
  };
});

vi.mock('@/router', () => ({
  default: {
    push: vi.fn(),
    currentRoute: { value: { fullPath: '/admin/manage-user' } },
  },
}));

import { useUserMutations } from '../useUserMutations';

interface AxiosMock {
  put: ReturnType<typeof vi.fn>;
  delete: ReturnType<typeof vi.fn>;
}
async function getAxiosMock(): Promise<AxiosMock> {
  const axios = await import('axios');
  return axios.default as unknown as AxiosMock;
}

describe('useUserMutations', () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it('deleteUser DELETE succeeds and invokes onSuccess', async () => {
    const axios = await getAxiosMock();
    axios.delete.mockResolvedValueOnce({ status: 200, data: { ok: true } });
    let succeeded = false;
    const m = useUserMutations({
      onSuccess: () => {
        succeeded = true;
      },
    });
    await m.deleteUser({ user_id: 7 });
    await flushPromises();
    expect(succeeded).toBe(true);
  });

  it('updateUser PUT sends intended fields and surfaces success', async () => {
    const axios = await getAxiosMock();
    let received: { user_details: Record<string, unknown> } | null = null;
    axios.put.mockImplementationOnce((_url: string, data: unknown) => {
      received = data as { user_details: Record<string, unknown> };
      return Promise.resolve({ status: 200, data: { ok: true } });
    });
    const m = useUserMutations();
    await m.updateUser({
      user_id: 7,
      user_name: 'alice',
      email: 'alice@example.org',
      abbreviation: 'AL',
      first_name: 'Alice',
      family_name: 'Liddell',
      user_role: 'Curator',
      approved: true,
      orcid: '0000-0002-1825-0097',
      comment: 'a note',
    });
    await flushPromises();
    expect(received?.user_details.user_id).toBe(7);
    expect(received?.user_details.approved).toBe(1);
    expect(received?.user_details.orcid).toBe('0000-0002-1825-0097');
    expect(received?.user_details.comment).toBe('a note');
  });

  it('updateUser PUT sends a cleared orcid as null and a cleared comment as an empty string', async () => {
    const axios = await getAxiosMock();
    let received: { user_details: Record<string, unknown> } | null = null;
    axios.put.mockImplementationOnce((_url: string, data: unknown) => {
      received = data as { user_details: Record<string, unknown> };
      return Promise.resolve({ status: 200, data: { ok: true } });
    });
    const m = useUserMutations();
    await m.updateUser({
      user_id: 7,
      user_name: 'alice',
      email: 'alice@example.org',
      abbreviation: 'AL',
      first_name: 'Alice',
      family_name: 'Liddell',
      user_role: 'Curator',
      approved: true,
      orcid: '',
      comment: '',
    });
    await flushPromises();
    // Both are sent, so they are persisted. The ORCID column is unique: null may
    // repeat across users, '' may not.
    expect(received?.user_details).toHaveProperty('orcid', null);
    expect(received?.user_details).toHaveProperty('comment', '');
  });

  it('generatePassword does not use Math.random and meets every rule', () => {
    const random = vi.spyOn(Math, 'random').mockReturnValue(0);
    const m = useUserMutations();
    const passwords = new Set(Array.from({ length: 50 }, () => m.generatePassword()));
    random.mockRestore();

    expect(passwords.size).toBe(50);
    expect(m.passwordValidation.value.isValid).toBe(true);
    expect([...passwords].every((pw) => pw.length === 16)).toBe(true);
  });

  it('ignores a second update while the first is running', async () => {
    const axios = await getAxiosMock();
    axios.put.mockClear();
    let answer: (value: unknown) => void = () => {};
    axios.put.mockImplementationOnce(() => new Promise((resolve) => (answer = resolve)));
    const m = useUserMutations();
    const payload = {
      user_id: 7,
      user_name: 'alice',
      email: 'alice@example.org',
      abbreviation: 'AL',
      first_name: 'Alice',
      family_name: 'Liddell',
      user_role: 'Curator',
      approved: true,
    };
    const first = m.updateUser(payload);
    await m.updateUser(payload);
    answer({ status: 200, data: { ok: true } });
    await first;
    expect(axios.put).toHaveBeenCalledTimes(1);
  });

  it('updateUser surfaces RFC 9457 problem+json detail on the toast', async () => {
    const axios = await getAxiosMock();
    const onToast = vi.fn();
    axios.put.mockRejectedValueOnce({
      response: { data: { detail: 'Cannot demote the last administrator', title: 'Forbidden' } },
    });
    const m = useUserMutations({ onToast });
    await expect(
      m.updateUser({
        user_id: 7,
        user_name: 'alice',
        email: 'alice@example.org',
        abbreviation: 'AL',
        first_name: 'Alice',
        family_name: 'Liddell',
        user_role: 'Viewer',
        approved: true,
      })
    ).rejects.toBeTruthy();
    await flushPromises();
    expect(onToast).toHaveBeenCalledWith(
      'Cannot demote the last administrator',
      'Error',
      'danger'
    );
  });

  it('changePassword PUT toggles isChangingPassword', async () => {
    const axios = await getAxiosMock();
    axios.put.mockResolvedValueOnce({ status: 200, data: { ok: true } });
    const m = useUserMutations();
    expect(m.isChangingPassword.value).toBe(false);
    const promise = m.changePassword({
      userId: 7,
      newPassword: 'Aa!1aaaaaaaaaaaa',
      confirmPassword: 'Aa!1aaaaaaaaaaaa',
    });
    expect(m.isChangingPassword.value).toBe(true);
    await promise;
    await flushPromises();
    expect(m.isChangingPassword.value).toBe(false);
  });

  it('changePassword rejects on mismatch without firing the request', async () => {
    const axios = await getAxiosMock();
    const m = useUserMutations();
    await expect(
      m.changePassword({ userId: 7, newPassword: 'Aa!1aaaaaaaaaaaa', confirmPassword: 'mismatch' })
    ).rejects.toThrow();
    expect(axios.put).not.toHaveBeenCalled();
  });

  it('generatePassword returns a 16-char string with at least one of each required class', () => {
    const m = useUserMutations();
    const pw = m.generatePassword();
    expect(pw.length).toBe(16);
    expect(/[a-z]/.test(pw)).toBe(true);
    expect(/[A-Z]/.test(pw)).toBe(true);
    expect(/[0-9]/.test(pw)).toBe(true);
    expect(/[!@#$%^&*]/.test(pw)).toBe(true);
  });
});
