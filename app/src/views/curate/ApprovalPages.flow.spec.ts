// views/curate/ApprovalPages.flow.spec.ts
/**
 * Approval-queue flows (ApproveReview and ApproveStatus) against a mocked
 * network: the real views, modals and forms, asserting which row a request
 * targets and what stays on screen when it fails.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { createPinia } from 'pinia';
import { http, HttpResponse } from 'msw';
import '@/plugins/axios';
import { flushRequests } from '@/test-utils/flushRequests';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';
import { buttonIn, dialog, flowStubs, recordWrites } from '@/test-utils/curationFlow';
import { useAuth } from '@/composables/useAuth';
import ApproveReview from './ApproveReview.vue';
import ApproveStatus from './ApproveStatus.vue';

const makeToast = vi.fn();
const announce = vi.fn();
vi.mock('@/composables', () => ({
  useToast: () => ({ makeToast }),
  useColorAndSymbols: () => ({ stoplights_style: {}, user_style: {}, user_icon: {} }),
  useText: () => ({ truncate: (s: string) => s, inheritance_short_text: {}, problematic_text: {} }),
  useAriaLive: () => ({ message: '', politeness: 'polite', announce }),
}));

const reviewRow = (n: number) => ({
  review_id: 100 + n,
  entity_id: 500 + n,
  symbol: `GENE${n}`,
  status_change: 1,
  newest_status: 200 + n,
});
const statusRow = (n: number) => ({ status_id: 200 + n, entity_id: 500 + n, symbol: `GENE${n}` });

/** One machine suggestion as the API sends it: every scalar in an array. */
const suggestionOf = (entityId: number) => ({
  entity_id: [entityId],
  vario_id: ['VariO:0508'],
  modifier_id: [1],
  vario_name: ['frameshift variation'],
  state: ['suggested'],
  max_strength: [1],
  sources: [],
});

interface ReadOptions {
  /** Paths that answer 500 until removed. */
  fail?: Set<string>;
  /** Paths whose answer waits for this promise. */
  slow?: Record<string, Promise<unknown>>;
}

function serveReads({ fail = new Set(), slow = {} }: ReadOptions = {}) {
  const read = (path: string, json: (id: number) => unknown) =>
    http.get(path, async ({ params, request }) => {
      const url = new URL(request.url);
      await slow[url.pathname];
      if (fail.has(url.pathname)) {
        return HttpResponse.json({ detail: 'database unavailable' }, { status: 500 });
      }
      return HttpResponse.json(json(Number(params.id)) as never);
    });
  server.use(
    http.get('*/api/list/*', () => HttpResponse.json([{ id: 1, label: 'Definitive' }])),
    http.get('*/api/entity/:id/variation/*', () => HttpResponse.json([])),
    http.get('*/api/curation/*', () => HttpResponse.json({ data: [] })),
    http.get('*/api/entity', async ({ request }) => {
      const id = Number(/\d+/.exec(new URL(request.url).searchParams.get('filter') ?? '')?.[0]);
      await slow[`entity ${id}`];
      return HttpResponse.json({ data: [{ entity_id: id, symbol: `GENE${id - 500}` }] });
    }),
    read('*/api/review', () => [reviewRow(1), reviewRow(2)]),
    read('*/api/status', () => [statusRow(1), statusRow(2)]),
    read('*/api/review/:id', (id) => [
      { review_id: id, entity_id: id + 400, synopsis: `Synopsis of ${id}`, comment: '' },
    ]),
    read('*/api/review/:id/phenotypes', () => []),
    read('*/api/review/:id/variation', () => []),
    read('*/api/review/:id/publications', () => []),
    read('*/api/status/:id', (id) => [
      {
        status_id: id,
        entity_id: id + 300,
        category_id: 1,
        comment: '',
        problematic: 0,
        status_approved: 0,
      },
    ])
  );
}

describe('approval page flows', () => {
  let wrapper: VueWrapper;

  beforeEach(() => {
    makeToast.mockClear();
    announce.mockClear();
    vi.stubEnv('VITE_API_URL', '');
    primeAuth();
  });
  afterEach(() => {
    wrapper?.unmount();
    useAuth().logout();
    vi.unstubAllEnvs();
  });

  async function mountPage(view: unknown) {
    wrapper = mount(view as never, {
      global: {
        plugins: [createPinia()],
        directives: { 'b-tooltip': {}, 'b-toggle': {} },
        stubs: { ...flowStubs, ReviewTable: { template: '<div />' } },
      },
    }) as unknown as VueWrapper;
    await flushRequests();
  }

  type Page = Record<string, (...args: unknown[]) => unknown>;
  /** What the row buttons call; the queue table itself is stubbed. */
  async function open(method: string, row: unknown) {
    (wrapper.vm as unknown as Page)[method](row, 0, null);
    await flushRequests();
  }
  const modal = (id: string) => dialog(wrapper, id)!;
  async function click(id: string, label: string) {
    await buttonIn(modal(id), label).trigger('click');
    await flushRequests();
  }
  const confirmDialog = async (id: string) => {
    await modal(id).find('[data-role="ok"]').trigger('click');
    await flushRequests();
  };
  const toasts = (variant: string) => makeToast.mock.calls.filter((call) => call[2] === variant);

  describe('editing a review', () => {
    it('keeps the modal and the text when the save fails, then saves the same review', async () => {
      serveReads();
      let failing = true;
      const writes = recordWrites(() =>
        failing ? { status: 500, json: { detail: 'lock wait timeout' } } : undefined
      );
      await mountPage(ApproveReview);
      await open('infoReview', reviewRow(2));
      await modal('review-modal').find('textarea').setValue('An hour of editing');
      await click('review-modal', 'Save Review');

      expect(modal('review-modal').find('textarea').element.value).toBe('An hour of editing');
      expect(toasts('success')).toHaveLength(0);
      expect(toasts('danger')).toHaveLength(1);

      failing = false;
      await click('review-modal', 'Save Review');
      expect(writes).toHaveLength(2);
      expect(writes[1]).toMatchObject({
        method: 'PUT',
        path: '/api/review/update',
        body: { review_json: { review_id: 102, entity_id: 502, synopsis: 'An hour of editing' } },
      });
      expect(modal('review-modal')).toBeUndefined();
      expect(toasts('success')).toHaveLength(1);
    });

    it('cannot save a review that did not load', async () => {
      serveReads({ fail: new Set(['/api/review/101/variation']) });
      const writes = recordWrites();
      await mountPage(ApproveReview);
      await open('infoReview', reviewRow(1));

      expect(modal('review-modal').find('[role="alert"]').text()).toContain('could not be loaded');
      expect(buttonIn(modal('review-modal'), 'Save Review').attributes('disabled')).toBeDefined();
      await click('review-modal', 'Save Review');
      expect(writes).toHaveLength(0);
    });

    it('never shows one entity above the review of another', async () => {
      let releaseFirst = () => {};
      const first = new Promise<void>((resolve) => (releaseFirst = resolve));
      serveReads({ slow: { 'entity 501': first, '/api/review/101': first } });
      await mountPage(ApproveReview);
      // No flushRequests() while an answer is held back: it waits for all of them.
      const page = wrapper.vm as unknown as Page;
      page.infoReview(reviewRow(1));
      await flushPromises();
      await buttonIn(modal('review-modal'), 'Cancel').trigger('click');
      page.infoReview(reviewRow(2));
      await vi.waitFor(() => {
        expect(modal('review-modal').find('.gene-badge').text()).toBe('GENE2');
        expect(modal('review-modal').find('textarea').element.value).toBe('Synopsis of 102');
      });
      releaseFirst();
      await flushRequests();

      expect(modal('review-modal').find('.gene-badge').text()).toBe('GENE2');
      expect(modal('review-modal').find('textarea').element.value).toBe('Synopsis of 102');
    });

    it('never offers the variation suggestions of one entity in the review of another', async () => {
      let releaseFirst = () => {};
      const first = new Promise<void>((resolve) => (releaseFirst = resolve));
      const asked: unknown[] = [];
      serveReads();
      server.use(
        http.get('*/api/entity/:id/variation/suggestions', async ({ params }) => {
          asked.push(params.id);
          if (params.id !== '501') return HttpResponse.json([]);
          await first;
          return HttpResponse.json([suggestionOf(501)]);
        })
      );
      const writes = recordWrites();
      await mountPage(ApproveReview);
      // No flushRequests() while an answer is held back: it waits for all of them.
      const page = wrapper.vm as unknown as Page;
      page.infoReview(reviewRow(1));
      await vi.waitFor(() => expect(asked).toEqual(['501']));
      await buttonIn(modal('review-modal'), 'Cancel').trigger('click');
      page.infoReview(reviewRow(2));
      await vi.waitFor(() => expect(asked).toEqual(['501', '502']));
      await flushRequests(300);
      expect(modal('review-modal').find('textarea').element.value).toBe('Synopsis of 102');
      releaseFirst();
      await flushRequests();

      expect(modal('review-modal').find('[data-testid="variation-zone-suggested"]').exists()).toBe(
        false
      );
      await modal('review-modal').find('textarea').setValue('Edited');
      await click('review-modal', 'Save Review');
      expect(writes[0].body).toMatchObject({
        review_json: { entity_id: 502, variation_ontology: [] },
      });
    });

    it('asks before closing with edits and keeps them when told to', async () => {
      serveReads();
      await mountPage(ApproveReview);
      await open('infoReview', reviewRow(1));
      await modal('review-modal').find('textarea').setValue('Unsaved');
      await click('review-modal', 'Cancel');
      await click('approve-review-confirm-discard', 'Keep editing');
      expect(modal('review-modal').find('textarea').element.value).toBe('Unsaved');

      await click('review-modal', 'Cancel');
      await click('approve-review-confirm-discard', 'Discard changes');
      expect(modal('review-modal')).toBeUndefined();

      await open('infoReview', reviewRow(1));
      expect(modal('review-modal').find('textarea').element.value).toBe('Synopsis of 101');
    });
  });

  describe('approving a review', () => {
    async function openApprove(withStatus: boolean) {
      await open('infoApproveReview', reviewRow(1));
      if (withStatus) await modal('approve-modal').find('input').setValue(true);
    }

    it('does not approve the status when the review could not be approved', async () => {
      serveReads();
      const writes = recordWrites(() => ({ status: 500, json: { detail: 'deadlock' } }));
      await mountPage(ApproveReview);
      await openApprove(true);
      await confirmDialog('approve-modal');

      expect(writes.map((w) => w.path)).toEqual(['/api/review/approve/101']);
      expect(modal('approve-modal')).toBeDefined();
      expect(announce).not.toHaveBeenCalledWith('Review approved successfully');
    });

    it('says when only the status failed and retries only the status', async () => {
      serveReads();
      let statusFails = true;
      const writes = recordWrites((write) =>
        write.path.startsWith('/api/status') && statusFails
          ? { status: 500, json: { detail: 'deadlock' } }
          : undefined
      );
      await mountPage(ApproveReview);
      await openApprove(true);
      await confirmDialog('approve-modal');

      expect(String(toasts('danger')[0][0])).toContain(
        'The review was approved, but the status was not: deadlock'
      );
      expect(modal('approve-modal')).toBeDefined();

      statusFails = false;
      await confirmDialog('approve-modal');
      expect(writes.map((w) => w.path)).toEqual([
        '/api/review/approve/101',
        '/api/status/approve/201',
        '/api/status/approve/201',
      ]);
      expect(modal('approve-modal')).toBeUndefined();
    });

    it('starts with the status switch off for the next review', async () => {
      serveReads();
      const writes = recordWrites();
      await mountPage(ApproveReview);
      await openApprove(true);
      await modal('approve-modal').find('[data-role="cancel"]').trigger('click');
      await open('infoApproveReview', reviewRow(2));
      await confirmDialog('approve-modal');

      expect(writes.map((w) => w.path)).toEqual(['/api/review/approve/102']);
    });

    it('sends one approval for a double click', async () => {
      serveReads();
      let release = () => {};
      const wait = new Promise<void>((resolve) => (release = resolve));
      const writes = recordWrites(() => ({ wait }));
      await mountPage(ApproveReview);
      await openApprove(false);
      const ok = modal('approve-modal').find('[data-role="ok"]').element as HTMLButtonElement;
      ok.click();
      ok.click();
      await flushRequests();
      release();
      await flushRequests();

      expect(writes).toHaveLength(1);
      expect(modal('approve-modal')).toBeUndefined();
    });

    it('approves all only after the switch is on and shows what the server skipped', async () => {
      serveReads();
      const summary = 'OK. 2 reviews approved. Dismissed 1 older pending reviews.';
      const writes = recordWrites(() => ({
        json: {
          message: [summary],
          skipped: [{ entity_id: 502, review_id: 90, approved_review_id: 102 }],
        },
      }));
      await mountPage(ApproveReview);
      await open('checkAllApprove', undefined);
      await confirmDialog('approveAllModal');
      expect(writes).toHaveLength(0);
      expect(modal('approveAllModal')).toBeDefined();

      await modal('approveAllModal').find('input').setValue(true);
      await confirmDialog('approveAllModal');
      expect(writes.map((w) => w.path)).toEqual(['/api/review/approve/all']);
      // A dismissed draft is somebody's work: name it, and do not auto-hide.
      expect(toasts('success')[0][0]).toBe(`${summary} Entities with a dismissed row: sysndd:502.`);
      expect(toasts('success')[0][3]).toBe(false);
    });
  });

  describe('the status queue', () => {
    it('approves the row that was opened even when another status was viewed before', async () => {
      serveReads({ fail: new Set(['/api/status/202']) });
      const writes = recordWrites();
      await mountPage(ApproveStatus);
      await open('infoStatus', statusRow(1));
      await click('status-modal', 'Cancel');
      await open('infoApproveStatus', statusRow(2));
      await confirmDialog('approve-modal');

      expect(writes.map((w) => w.path)).toEqual(['/api/status/approve/202']);
    });

    it('keeps the dialog open when an approval or a dismissal fails', async () => {
      serveReads();
      recordWrites(() => ({ status: 500, json: { detail: 'deadlock' } }));
      await mountPage(ApproveStatus);
      await open('infoApproveStatus', statusRow(1));
      await confirmDialog('approve-modal');
      expect(modal('approve-modal')).toBeDefined();
      await modal('approve-modal').find('[data-role="cancel"]').trigger('click');

      await open('infoDismissStatus', statusRow(1));
      await confirmDialog('dismiss-modal');
      expect(modal('dismiss-modal')).toBeDefined();
      expect(announce).not.toHaveBeenCalledWith('Status dismissed successfully');
    });

    it('keeps the edited status after a failed save and saves the opened row on retry', async () => {
      serveReads();
      let failing = true;
      const writes = recordWrites(() => (failing ? { status: 500, json: {} } : undefined));
      await mountPage(ApproveStatus);
      await open('infoStatus', statusRow(2));
      await modal('status-modal').find('textarea').setValue('Needs another look');
      await click('status-modal', 'Save Status');
      expect(modal('status-modal').find('textarea').element.value).toBe('Needs another look');

      failing = false;
      await click('status-modal', 'Save Status');
      expect(writes[1]).toMatchObject({
        method: 'PUT',
        path: '/api/status/update',
        body: {
          status_json: { status_id: 202, entity_id: 502, comment: 'Needs another look' },
        },
      });
      expect(modal('status-modal')).toBeUndefined();
    });

    it('cannot save a status that did not load', async () => {
      serveReads({ fail: new Set(['/api/status/201']) });
      const writes = recordWrites();
      await mountPage(ApproveStatus);
      await open('infoStatus', statusRow(1));
      expect(modal('status-modal').find('[role="alert"]').text()).toContain('could not be loaded');
      expect(buttonIn(modal('status-modal'), 'Save Status').attributes('disabled')).toBeDefined();
      expect(writes).toHaveLength(0);
    });
  });
});
