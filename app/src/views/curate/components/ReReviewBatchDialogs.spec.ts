// views/curate/components/ReReviewBatchDialogs.spec.ts
/**
 * The batch dialogs against the real workflow composable and a mocked network:
 * a refused write (the API answers 409 for an assigned, started or archived
 * batch) must leave the dialog open with the choices and show the reason.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { defineComponent, h, reactive } from 'vue';
import { mount, type VueWrapper } from '@vue/test-utils';
import { createPinia, setActivePinia } from 'pinia';
import { http, HttpResponse } from 'msw';
import '@/plugins/axios';
import { flushRequests } from '@/test-utils/flushRequests';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';
import { flowStubs, recordWrites } from '@/test-utils/curationFlow';
import { useAuth } from '@/composables/useAuth';
import { useManageReReview } from '@/views/curate/composables/useManageReReview';
import ReReviewBatchDialogs from './ReReviewBatchDialogs.vue';

const onToast = vi.fn();

function mountDialogs() {
  const ctrl = reactive(useManageReReview({ onToast, announce: vi.fn() }));
  const Host = defineComponent({
    setup: () => () =>
      h(ReReviewBatchDialogs, {
        reassignShow: ctrl.reassignModalShow,
        'onUpdate:reassignShow': (value: boolean) => (ctrl.reassignModalShow = value),
        reassignBatchId: ctrl.reassignBatchId,
        reassignNewUserId: ctrl.reassignNewUserId,
        userOptions: [{ value: 5, text: 'reviewer' }],
        isReassigning: ctrl.isReassigning,
        recalculateShow: ctrl.recalculateModalShow,
        'onUpdate:recalculateShow': (value: boolean) => (ctrl.recalculateModalShow = value),
        recalculateBatchId: ctrl.recalculateBatchId,
        recalculateCriteria: ctrl.recalculateCriteria,
        statusOptions: [],
        isRecalculating: ctrl.isRecalculating,
        onReassign: ctrl.handleBatchReassignment,
        onRecalculate: ctrl.handleBatchRecalculation,
      }),
  });
  return { ctrl, wrapper: mount(Host, { global: { stubs: flowStubs } }) };
}

describe('ReReviewBatchDialogs', () => {
  let wrapper: VueWrapper;

  beforeEach(() => {
    onToast.mockClear();
    setActivePinia(createPinia());
    vi.stubEnv('VITE_API_URL', '');
    primeAuth();
    server.use(
      http.get('*/api/re_review/assignment_table', () => HttpResponse.json([])),
      http.get('*/api/re_review/entities/available', () => HttpResponse.json({ data: [] }))
    );
  });
  afterEach(() => {
    wrapper?.unmount();
    useAuth().logout();
    vi.unstubAllEnvs();
  });

  it.each([
    ['reassign', 'openReassignModal', 'reassignModalShow'],
    ['recalculate', 'openRecalculateModal', 'recalculateModalShow'],
  ] as const)(
    'a refused %s keeps the dialog open; the retry closes it',
    async (name, open, shown) => {
      const reason = 'This batch is archived and cannot be assigned.';
      const writes = recordWrites((_write, index) =>
        index === 0 ? { status: 409, json: { status: [409], message: [reason] } } : undefined
      );
      const mounted = mountDialogs();
      wrapper = mounted.wrapper as unknown as VueWrapper;
      mounted.ctrl[open]({ re_review_batch: 42, user_id: 5 } as never);
      await flushRequests();

      // A double click is one request.
      const ok = wrapper.find('[data-role="ok"]');
      void ok.trigger('click');
      void ok.trigger('click');
      await flushRequests();
      expect(writes.map((write) => write.path)).toEqual([`/api/re_review/batch/${name}`]);
      expect(mounted.ctrl[shown]).toBe(true);
      expect(onToast.mock.calls).toEqual([[reason, 'Error', 'danger']]);

      await wrapper.find('[data-role="ok"]').trigger('click');
      await flushRequests();
      expect(writes).toHaveLength(2);
      expect(mounted.ctrl[shown]).toBe(false);
    }
  );
});
