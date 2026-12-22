// Every admin action that saves first and mails afterwards must say when the
// mail did not go out. The answers below have the shape R really sends: scalars
// arrive as one-element arrays.

import { afterEach, beforeEach, describe, expect, it, vi, type Mock } from 'vitest';
import { flushPromises } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { http, HttpResponse } from 'msw';

import { server } from '@/test-utils/mocks/server';
import { useBulkUserActions } from '@/views/admin/composables/useBulkUserActions';
import { useUserMutations } from '@/views/admin/composables/useUserMutations';
import { useManageReReview } from '@/views/curate/composables/useManageReReview';
import { useUserApprovalQueue } from '@/views/curate/composables/useUserApprovalQueue';

vi.mock('@/router', () => ({
  default: { push: vi.fn(), currentRoute: { value: { fullPath: '/' } } },
}));

const envBag = import.meta.env as unknown as Record<string, string>;
const originalViteApiUrl = envBag.VITE_API_URL;

const EDIT = {
  user_id: 4,
  user_name: 'dora',
  email: 'd@example.org',
  abbreviation: 'DO',
  first_name: 'D',
  family_name: 'O',
  user_role: 'Viewer',
  approved: 1,
};

function expectWarning(onToast: Mock<(...args: unknown[]) => void>, name: string): string {
  const [message, , variant, autoHide] = onToast.mock.lastCall as unknown as [
    string,
    string,
    string,
    boolean,
  ];
  expect(message).toContain(name);
  expect(variant).toBe('warning');
  expect(autoHide).toBe(false);
  return message;
}

describe('mail that could not be sent', () => {
  let onToast: Mock<(...args: unknown[]) => void>;

  beforeEach(() => {
    setActivePinia(createPinia());
    envBag.VITE_API_URL = '';
    onToast = vi.fn<(...args: unknown[]) => void>();
    server.use(
      http.get('*/api/user/table', () => HttpResponse.json({ data: [] })),
      http.get('*/api/re_review/assignment_table', () => HttpResponse.json([]))
    );
  });
  afterEach(() => {
    envBag.VITE_API_URL = originalViteApiUrl;
  });

  it('is reported after approving one user', async () => {
    server.use(
      http.put('*/api/user/approval', () =>
        HttpResponse.json({ message: ['ok'], user_name: ['alice'], email_sent: [false] })
      )
    );
    const onAnnounce = vi.fn();
    const queue = useUserApprovalQueue({ onToast, onAnnounce });
    await expect(queue.handleUserApproval(1, true)).resolves.toBe(true);
    await flushPromises();

    expect(onToast).toHaveBeenCalledTimes(1);
    expect(expectWarning(onToast, 'alice')).toContain('Forgot your password?');
    expect(onAnnounce).toHaveBeenCalledWith(expect.stringContaining('alice'), 'assertive');
  });

  it('names every user after a bulk approval', async () => {
    server.use(
      http.post('*/api/user/bulk_approve', () =>
        HttpResponse.json({ processed: [3], message: ['ok'], email_failed: ['bob', 'carol'] })
      )
    );
    const onSuccess = vi.fn();
    await useBulkUserActions({ onToast, onSuccess }).bulkApprove([1, 2, 3]);

    expect(expectWarning(onToast, 'bob, carol')).toContain('Forgot your password?');
    expect(onSuccess).toHaveBeenCalled();
  });

  it('is reported when the edit dialog activates an account', async () => {
    server.use(
      http.put('*/api/user/update', () =>
        HttpResponse.json({ message: ['ok'], email_sent: [false], email_error: ['smtp down'] })
      )
    );
    await useUserMutations({ onToast }).updateUser(EDIT);

    expect(onToast).toHaveBeenCalledTimes(1);
    expect(expectWarning(onToast, 'dora')).toContain('Forgot your password?');
  });

  it('is reported after assigning a batch, with the hint not to repeat it', async () => {
    server.use(
      http.put('*/api/re_review/batch/assign', () =>
        HttpResponse.json({
          message: ['ok'],
          batch_number: [12],
          entity_count: [20],
          user_name: ['eve'],
          email_sent: [false],
        })
      )
    );
    const ctrl = useManageReReview({ onToast, announce: vi.fn() });
    ctrl.user_id_assignment.value = 7;
    await ctrl.handleNewBatchAssignment();

    const message = expectWarning(onToast, 'eve');
    expect(message).toContain('Batch 12');
    expect(message).toContain('do not assign it again');
  });

  it('is not mentioned when all mail went out or none was due', async () => {
    server.use(
      http.post('*/api/user/bulk_approve', () =>
        HttpResponse.json({ processed: [1], message: ['ok'], email_failed: [] })
      ),
      http.put('*/api/user/update', () => HttpResponse.json({ message: ['ok'] }))
    );
    await useBulkUserActions({ onToast }).bulkApprove([1]);
    await useUserMutations({ onToast }).updateUser(EDIT);

    expect(onToast.mock.calls.map((call) => call[2])).toEqual(['success', 'success']);
  });
});
