// views/review/Review.flow.spec.ts
/**
 * Re-review page flows against a mocked network: the real view, forms and
 * modals, asserting which row a request targets and what stays on screen.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { mount, type VueWrapper } from '@vue/test-utils';
import { createPinia } from 'pinia';
import { http, HttpResponse } from 'msw';
import '@/plugins/axios';
import { flushRequests } from '@/test-utils/flushRequests';
import { server } from '@/test-utils/mocks/server';
import { endSessionInOtherTab } from '@/test-utils/otherTab';
import { primeAuth } from '@/test-utils/primeAuth';
import { buttonIn, dialog, flowStubs, recordWrites } from '@/test-utils/curationFlow';
import { useAuth } from '@/composables/useAuth';
import router from '@/router';
import { markAuthGuard } from '@/router/signInRedirect';
import { extractApiErrorMessage } from '@/utils/api-errors';
import Review from './Review.vue';

const makeToast = vi.fn();
vi.mock('@/composables', async () => ({
  useToast: () => ({ makeToast }),
  useColorAndSymbols: () => ({ user_icon: {}, user_style: {}, ndd_icon_text: {} }),
  useText: () => ({ empty_table_text: {}, data_age_text: {} }),
  useAriaLive: () => ({ message: '', politeness: 'polite', announce: vi.fn() }),
}));

vi.mock('@/router', () => ({
  default: { push: vi.fn(), currentRoute: { value: { path: '/x', fullPath: '/x' } } },
}));

const row = (n: number) => ({
  re_review_entity_id: 700 + n,
  entity_id: 500 + n,
  review_id: 100 + n,
  status_id: 200 + n,
  re_review_review_saved: 0,
  re_review_status_saved: 0,
});

/** Read routes for two queue rows; `fail` names paths that answer 500. */
function serveReads(fail: string[] = [], table = () => HttpResponse.json([row(1), row(2)])) {
  const read = (path: string, json: (id: number) => unknown) =>
    http.get(path, ({ params, request }) =>
      fail.includes(new URL(request.url).pathname)
        ? HttpResponse.json({ detail: 'database unavailable' }, { status: 500 })
        : HttpResponse.json(json(Number(params.id)) as never)
    );
  server.use(
    http.get('*/api/re_review/table', table),
    http.get('*/api/list/*', () => HttpResponse.json([{ id: 1, label: 'Definitive' }])),
    http.get('*/api/entity', () => HttpResponse.json({ data: [{ symbol: 'CHD8' }] })),
    http.get('*/api/entity/:id/variation_provenance', () => HttpResponse.json([])),
    http.get('*/api/curation/*', () => HttpResponse.json({ data: [] })),
    read('*/api/review/:id', (id) => [
      {
        review_id: id,
        entity_id: id + 400,
        synopsis: `Published synopsis of review ${id}`,
        comment: '',
        review_user_name: 'curator',
        review_user_role: 'Curator',
        review_date: '2026-01-01',
      },
    ]),
    read('*/api/review/:id/phenotypes', () => []),
    read('*/api/review/:id/variation', () => []),
    read('*/api/review/:id/publications', () => []),
    read('*/api/status/:id', (id) => [
      { status_id: id, entity_id: id + 300, category_id: 1, comment: '', problematic: 0 },
    ])
  );
}

async function mountPage(): Promise<VueWrapper> {
  const wrapper = mount(Review as never, {
    global: {
      plugins: [createPinia()],
      stubs: { ...flowStubs, ReviewQueueTable: { name: 'ReviewQueueTable', template: '<div />' } },
    },
  }) as unknown as VueWrapper;
  await flushRequests();
  return wrapper;
}

const queue = (wrapper: VueWrapper) => wrapper.findComponent({ name: 'ReviewQueueTable' }).vm;
const toasts = (variant: string) => makeToast.mock.calls.filter((call) => call[2] === variant);

describe('re-review page flows', () => {
  let wrapper: VueWrapper;

  beforeEach(() => {
    makeToast.mockClear();
    vi.stubEnv('VITE_API_URL', '');
    primeAuth();
  });
  afterEach(() => {
    wrapper?.unmount();
    useAuth().logout();
    vi.unstubAllEnvs();
  });

  async function openReview(n: number) {
    queue(wrapper).$emit('info-review', row(n));
    await flushRequests();
  }

  it('saves the opened row and continues with the review id the API returns', async () => {
    let tableCalls = 0;
    serveReads([], () => {
      tableCalls += 1;
      return tableCalls === 1
        ? HttpResponse.json([row(1), row(2)])
        : HttpResponse.json({} as never, { status: 503 });
    });
    const writes = recordWrites(() => ({
      json: { status: 200, message: 'OK', entry: [{ review_id: 901 }] },
    }));
    wrapper = await mountPage();
    await openReview(2);
    await dialog(wrapper, 'review-modal')!
      .find('textarea')
      .setValue('A corrected synopsis for this entity');
    await buttonIn(dialog(wrapper, 'review-modal')!, 'Save Review').trigger('click');
    await flushRequests();

    expect(writes).toHaveLength(1);
    expect(writes[0]).toMatchObject({
      method: 'PUT',
      path: '/api/review/update',
      query: { re_review: 'true', re_review_entity_id: '702' },
      body: {
        review_json: {
          review_id: 102,
          entity_id: 502,
          synopsis: 'A corrected synopsis for this entity',
        },
      },
    });
    expect(dialog(wrapper, 'review-modal')).toBeUndefined();

    // The approved review stays published; the edit lives in the new row, and
    // the queue must point at it even though the reload failed.
    const items = (wrapper.vm as unknown as { items: Array<Record<string, unknown>> }).items;
    expect(items.map((item) => item.review_id)).toEqual([101, 901]);
    expect(items[1].re_review_review_saved).toBe(1);
  });

  it('does not open the editor when the review could not be loaded', async () => {
    serveReads(['/api/review/101/publications']);
    const writes = recordWrites();
    wrapper = await mountPage();
    await openReview(1);

    expect(dialog(wrapper, 'review-modal')).toBeUndefined();
    expect(toasts('danger')).toHaveLength(1);
    await (
      wrapper.vm as unknown as { submitReviewChange: () => Promise<void> }
    ).submitReviewChange();
    expect(writes).toHaveLength(0);
  });

  it('keeps the editor and the text after a failed save, and the retry reaches the same row', async () => {
    serveReads();
    const writes = recordWrites((_write, index) => (index === 0 ? { status: 500 } : undefined));
    wrapper = await mountPage();
    await openReview(1);
    const text = 'A synopsis that must not get lost';
    await dialog(wrapper, 'review-modal')!.find('textarea').setValue(text);
    await buttonIn(dialog(wrapper, 'review-modal')!, 'Save Review').trigger('click');
    await flushRequests();

    const editor = dialog(wrapper, 'review-modal')!;
    expect(editor.find('textarea').element.value).toBe(text);
    expect(toasts('success')).toHaveLength(0);

    await buttonIn(editor, 'Save Review').trigger('click');
    await flushRequests();
    expect(writes.map((write) => write.body)).toEqual([writes[0].body, writes[0].body]);
    expect(dialog(wrapper, 'review-modal')).toBeUndefined();
  });

  it('sends one request for a double click and cannot be cancelled while saving', async () => {
    serveReads();
    let release!: () => void;
    const wait = new Promise<void>((resolve) => (release = resolve));
    const writes = recordWrites(() => ({ wait }));
    wrapper = await mountPage();
    await openReview(1);
    const save = buttonIn(dialog(wrapper, 'review-modal')!, 'Save Review');
    void save.trigger('click');
    void save.trigger('click');
    await vi.waitFor(() => expect(writes).toHaveLength(1));

    const editor = dialog(wrapper, 'review-modal')!;
    expect(buttonIn(editor, 'Save Review').attributes('disabled')).toBeDefined();
    await editor.find('.btn-close').trigger('click');
    expect(dialog(wrapper, 'review-modal')).toBeDefined();

    release();
    await flushRequests();
    expect(writes).toHaveLength(1);
    expect(dialog(wrapper, 'review-modal')).toBeUndefined();
  });

  it('names the re-review row of a status save and continues with the returned id', async () => {
    let tableCalls = 0;
    serveReads([], () => {
      tableCalls += 1;
      return tableCalls === 1
        ? HttpResponse.json([row(1), row(2)])
        : HttpResponse.json({} as never, { status: 503 });
    });
    const writes = recordWrites(() => ({
      json: { status: 200, message: 'OK', entry: [902] },
    }));
    wrapper = await mountPage();
    for (let attempt = 0; attempt < 2; attempt += 1) {
      const current = (wrapper.vm as unknown as { items: ReturnType<typeof row>[] }).items[1];
      queue(wrapper).$emit('info-status', current);
      await flushRequests();
      await dialog(wrapper, 'status-modal')!.find('textarea').setValue(`Comment ${attempt}`);
      await buttonIn(dialog(wrapper, 'status-modal')!, 'Save Status').trigger('click');
      await flushRequests();
    }

    expect(writes.map((write) => [write.path, write.query])).toEqual([
      ['/api/status/update', { re_review: 'true', re_review_entity_id: '702' }],
      ['/api/status/update', { re_review: 'true', re_review_entity_id: '702' }],
    ]);
    const ids = writes.map(
      (write) => (write.body as { status_json: { status_id: number } }).status_json.status_id
    );
    expect(ids).toEqual([202, 902]);
  });

  it('says where the draft of the unticked part went', async () => {
    serveReads([], () => HttpResponse.json([{ ...row(1), re_review_status_saved: 1 }, row(2)]));
    recordWrites();
    wrapper = await mountPage();
    for (const n of [1, 2]) {
      const items = (wrapper.vm as unknown as { items: ReturnType<typeof row>[] }).items;
      queue(wrapper).$emit('info-approve', items[n - 1]);
      await flushRequests();
      await dialog(wrapper, 'approve-modal')!.find('#approveReviewSwitch').setValue(true);
      await dialog(wrapper, 'approve-modal')!.find('[data-role="ok"]').trigger('click');
      await flushRequests();
    }
    expect(toasts('success').map((call) => call[0])).toEqual([
      'Review approved. The status draft is still pending on the Approve status page',
      'Review approved',
    ]);
  });

  it('approves only the ticked part and starts unticked for the next entity', async () => {
    serveReads();
    const writes = recordWrites();
    wrapper = await mountPage();

    queue(wrapper).$emit('info-approve', row(1));
    await flushRequests();
    const modal = dialog(wrapper, 'approve-modal')!;
    expect(modal.find('[data-role="ok"]').attributes('disabled')).toBeDefined();
    await modal.find('#approveReviewSwitch').setValue(true);
    await modal.find('[data-role="ok"]').trigger('click');
    await flushRequests();

    expect(writes).toEqual([
      {
        method: 'PUT',
        path: '/api/re_review/approve/701',
        query: { review_ok: 'true' },
        body: undefined,
      },
    ]);

    queue(wrapper).$emit('info-approve', row(2));
    await flushRequests();
    const next = dialog(wrapper, 'approve-modal')!;
    await next.find('#approveStatusSwitch').setValue(true);
    await next.find('[data-role="cancel"]').trigger('click');
    queue(wrapper).$emit('info-approve', row(1));
    await flushRequests();
    const reopened = dialog(wrapper, 'approve-modal')!;
    expect(reopened.find<HTMLInputElement>('#approveStatusSwitch').element.checked).toBe(false);
    expect(reopened.find('[data-role="ok"]').attributes('disabled')).toBeDefined();
    expect(writes).toHaveLength(1);
  });

  it.each([
    ['info-submit', 'submit-modal', '/api/re_review/submit'],
    ['info-refuse', 'refuse-modal', '/api/re_review/refuse/701'],
  ])(
    '%s keeps its dialog open and reports no success when the write fails',
    async (event, id, path) => {
      serveReads();
      const writes = recordWrites((_write, index) => (index === 0 ? { status: 500 } : undefined));
      wrapper = await mountPage();
      queue(wrapper).$emit(event, row(1));
      await flushRequests();
      await dialog(wrapper, id)!.find('[data-role="ok"]').trigger('click');
      await flushRequests();

      expect(writes[0].path).toBe(path);
      expect(dialog(wrapper, id)).toBeDefined();
      expect(toasts('success')).toHaveLength(0);
      expect(toasts('danger')).toHaveLength(1);

      await dialog(wrapper, id)!.find('[data-role="ok"]').trigger('click');
      await flushRequests();
      expect(dialog(wrapper, id)).toBeUndefined();
      expect(toasts('success')).toHaveLength(1);
    }
  );

  /** The queue answers once, then fails. */
  function serveQueueOnce() {
    let calls = 0;
    serveReads([], () => {
      calls += 1;
      return calls === 1
        ? HttpResponse.json([row(1), row(2)])
        : HttpResponse.json({} as never, { status: 503 });
    });
    return () => calls;
  }
  const listed = () =>
    (wrapper.vm as unknown as { items: ReturnType<typeof row>[] }).items.map(
      (item) => item.re_review_entity_id
    );

  it.each([
    ['info-submit', 'submit-modal'],
    ['info-refuse', 'refuse-modal'],
    ['info-approve', 'approve-modal'],
  ])('%s takes the finished row off the list even when it cannot reload', async (event, id) => {
    serveQueueOnce();
    recordWrites();
    wrapper = await mountPage();
    queue(wrapper).$emit(event, row(1));
    await flushRequests();
    if (id === 'approve-modal') {
      await dialog(wrapper, id)!.find('#approveReviewSwitch').setValue(true);
    }
    await dialog(wrapper, id)!.find('[data-role="ok"]').trigger('click');
    await flushRequests();

    expect(dialog(wrapper, id)).toBeUndefined();
    expect(listed()).toEqual([702]);
  });

  it('explains a refused approval, closes the dialog and reloads, but keeps the row', async () => {
    // The re-review itself may still be open: only the reload can tell.
    const reason = 'The review (101) was already dismissed.';
    const calls = serveQueueOnce();
    recordWrites(() => ({ status: 409, json: { title: 'Conflict', detail: reason } }));
    wrapper = await mountPage();
    queue(wrapper).$emit('info-approve', row(1));
    await flushRequests();
    await dialog(wrapper, 'approve-modal')!.find('#approveReviewSwitch').setValue(true);
    await dialog(wrapper, 'approve-modal')!.find('[data-role="ok"]').trigger('click');
    await flushRequests();

    expect(extractApiErrorMessage(toasts('danger')[0][0], '')).toBe(reason);
    expect(toasts('success')).toHaveLength(0);
    expect(dialog(wrapper, 'approve-modal')).toBeUndefined();
    expect(calls()).toBe(2);
    expect(listed()).toEqual([701, 702]);
  });

  it.each([
    ['review', 'info-review', 'Save Review'],
    ['status', 'info-status', 'Save Status'],
  ])('offers the typed %s back after the session expired on save', async (kind, event, save) => {
    serveReads();
    let expired = true;
    const writes = recordWrites(() =>
      expired ? { status: 401, json: { error: 'Authentication required' } } : undefined
    );
    wrapper = await mountPage();
    const openEditor = async () => {
      queue(wrapper).$emit(event, row(1));
      await flushRequests();
      return dialog(wrapper, `${kind}-modal`)!;
    };
    const first = await openEditor();
    await first.find('textarea').setValue('An hour of editing');
    await buttonIn(first, save).trigger('click');
    await flushRequests();
    expect(useAuth().isAuthenticated.value).toBe(false);
    expect(toasts('warning')).toHaveLength(1);
    wrapper.unmount();

    expired = false;
    primeAuth();
    wrapper = await mountPage();
    const editor = await openEditor();
    expect(editor.find('textarea').element.value).not.toBe('An hour of editing');
    await buttonIn(editor, 'Restore my changes').trigger('click');
    expect(editor.find('textarea').element.value).toBe('An hour of editing');
    await buttonIn(editor, save).trigger('click');
    await flushRequests();
    expect(JSON.stringify(writes[1].body)).toContain('An hour of editing');

    expect((await openEditor()).text()).not.toContain('Restore my changes');
  });

  it('keeps the text for its author when another tab had already signed out', async () => {
    serveReads();
    const guard = () => true;
    markAuthGuard(guard);
    Object.assign(router.currentRoute.value, { matched: [{ beforeEnter: guard }] });
    vi.mocked(router.push).mockClear();
    const { user } = primeAuth();
    recordWrites(() => ({ status: 401, json: { error: 'Authentication required' } }));
    wrapper = await mountPage();
    await openReview(1);
    const editor = dialog(wrapper, 'review-modal')!;
    await editor.find('textarea').setValue('An hour of editing');
    endSessionInOtherTab();
    await buttonIn(editor, 'Save Review').trigger('click');
    await flushRequests();
    expect(router.push).toHaveBeenCalledWith(expect.objectContaining({ path: '/Login' }));
    wrapper.unmount();

    for (const [userId, offered] of [
      [99, false],
      [user.user_id![0], true],
    ] as const) {
      primeAuth(`token-${userId}`, { ...user, user_id: [userId] });
      wrapper = await mountPage();
      await openReview(1);
      expect(dialog(wrapper, 'review-modal')!.text().includes('Restore my changes')).toBe(offered);
      wrapper.unmount();
    }
  });

  it('does not keep text the user cancelled before the session ended', async () => {
    serveReads();
    wrapper = await mountPage();
    await openReview(1);
    const editor = dialog(wrapper, 'review-modal')!;
    await editor.find('textarea').setValue('Given up');
    await buttonIn(editor, 'Cancel').trigger('click');
    useAuth().handle401();

    expect(toasts('warning')).toHaveLength(0);
    expect(localStorage.length).toBe(0);
  });

  it('does not say the batch application was sent when it failed', async () => {
    serveReads();
    server.use(
      http.get('*/api/re_review/batch/apply', () => HttpResponse.json({}, { status: 500 }))
    );
    wrapper = await mountPage();
    queue(wrapper).$emit('new-batch');
    await flushRequests();

    expect(toasts('danger')).toHaveLength(1);
    expect(toasts('success')).toHaveLength(0);
  });
});
