// views/curate/ModifyEntity.flow.spec.ts
/**
 * ModifyEntity flows against a mocked network: the real view, forms and
 * composables, asserting which entity a request targets and what stays on
 * screen when a step is refused or fails.
 */

import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { mount, type VueWrapper } from '@vue/test-utils';
import { createPinia } from 'pinia';
import { http, HttpResponse } from 'msw';
import '@/plugins/axios';
import { flushRequests } from '@/test-utils/flushRequests';
import { server } from '@/test-utils/mocks/server';
import { primeAuth } from '@/test-utils/primeAuth';
import { buttonIn, dialog, flowStubs, recordWrites } from '@/test-utils/curationFlow';
import { useAuth } from '@/composables/useAuth';
import ModifyEntity from './ModifyEntity.vue';

const makeToast = vi.fn();
vi.mock('@/composables', () => ({
  useToast: () => ({ makeToast }),
  useColorAndSymbols: () => ({ stoplights_style: {}, ndd_icon_style: {}, ndd_icon: {} }),
  useText: () => ({ truncate: (s: string) => s, inheritance_short_text: {}, empty_table_text: {} }),
  useAriaLive: () => ({ message: '', politeness: 'polite', announce: vi.fn() }),
}));

vi.mock('@/router', () => ({
  default: { push: vi.fn(), currentRoute: { value: { path: '/x', fullPath: '/x' } } },
}));

const DISCARD = 'modify-entity-confirm-discard';

/** Read routes for any entity; paths in `fail` answer 500 until removed. */
function serveReads(fail = new Set<string>()) {
  const read = (path: string, json: (id: number) => unknown) =>
    http.get(path, ({ params, request }) =>
      fail.has(new URL(request.url).pathname)
        ? HttpResponse.json({ detail: 'database unavailable' }, { status: 500 })
        : HttpResponse.json(json(Number(params.id)) as never)
    );
  server.use(
    http.get('*/api/list/*', () => HttpResponse.json([{ id: 2, label: 'Moderate' }])),
    http.get('*/api/curation/*', () => HttpResponse.json({ data: [] })),
    http.get('*/api/entity/:id/variation/*', () => HttpResponse.json([])),
    http.get('*/api/entity/:id/variation_provenance', () => HttpResponse.json([])),
    http.get('*/api/entity', entityRows),
    http.get('*/api/entity/', entityRows),
    read('*/api/entity/:id/review', (id) => [
      { review_id: id + 1000, entity_id: id, synopsis: `Synopsis of ${id}`, comment: '' },
    ]),
    read('*/api/entity/:id/phenotypes', () => []),
    read('*/api/entity/:id/variation', () => []),
    read('*/api/entity/:id/publications', () => []),
    read('*/api/entity/:id/status', (id) => [
      { status_id: id + 2000, entity_id: id, category_id: 2, comment: '', problematic: 0 },
    ])
  );
}

function entityRows({ request }: { request: Request }) {
  const id = Number(/\d+/.exec(new URL(request.url).searchParams.get('filter') ?? '')?.[0]);
  return HttpResponse.json({
    data: [
      { entity_id: id, symbol: `GENE${id}`, disease_ontology_id_version: 'MONDO:1', category: 'x' },
    ],
  });
}

const AutocompleteStub = {
  name: 'AutocompleteInput',
  props: ['modelValue', 'displayValue', 'inputId', 'disabled'],
  emits: ['update:modelValue', 'update:displayValue', 'search'],
  template: '<input :data-label="displayValue" :disabled="disabled" />',
};

describe('modify entity page flows', () => {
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

  async function mountPage() {
    wrapper = mount(ModifyEntity as never, {
      attachTo: document.body,
      global: {
        plugins: [createPinia()],
        stubs: {
          ...flowStubs,
          AutocompleteInput: AutocompleteStub,
          ReactivateEntityPanel: true,
          EntityInfoHeader: {
            props: ['entity'],
            template: '<div class="selected">{{ entity.entity_id }}</div>',
          },
        },
      },
    }) as unknown as VueWrapper;
    await flushRequests();
  }

  /** Emits what the real autocomplete emits, in its order. Ids arrive as text. */
  async function pick(inputId: string, id: string | null, label = '') {
    const box = wrapper
      .findAllComponents({ name: 'AutocompleteInput' })
      .find((c) => (c.props() as { inputId: string }).inputId === inputId)!;
    box.vm.$emit('update:modelValue', id);
    box.vm.$emit('update:displayValue', label);
    await flushRequests();
  }
  const selectEntity = (id: number) => pick('entity-select', String(id), `GENE${id}`);
  const selected = () => wrapper.find('.selected');

  async function openWorkflow(label: string) {
    await wrapper.find(`button[aria-label="${label}"]`).trigger('click');
    await flushRequests();
  }
  const page = () => wrapper.find('.modify-entity-workflow');
  const submitButton = () => wrapper.find('button[type="submit"]');
  async function submit() {
    await submitButton().trigger('click');
    await flushRequests();
  }
  async function answer(label: string) {
    await buttonIn(dialog(wrapper, DISCARD)!, label).trigger('click');
    await flushRequests();
  }

  it('closes the open workflow when another entity is selected, so its data cannot be submitted', async () => {
    serveReads();
    const writes = recordWrites();
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify review');
    expect(wrapper.find('textarea').element.value).toBe('Synopsis of 11');

    await selectEntity(22);
    expect(selected().text()).toBe('22');
    expect(wrapper.find('textarea').exists()).toBe(false);

    await openWorkflow('Modify review');
    await wrapper.find('textarea').setValue('Edited for 22');
    await submit();

    expect(writes).toHaveLength(1);
    expect(writes[0]).toMatchObject({
      method: 'POST',
      path: '/api/review/create',
      body: { review_json: { entity_id: 22, synopsis: 'Edited for 22' } },
    });
    expect(selected().exists()).toBe(false);
  });

  it('asks before another entity, another workflow or Cancel throws edits away', async () => {
    serveReads();
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify review');
    await wrapper.find('textarea').setValue('Half an hour of work');

    await selectEntity(22);
    expect(dialog(wrapper, DISCARD)).toBeDefined();
    await answer('Keep editing');
    expect(selected().text()).toBe('11');
    expect(wrapper.find('input[data-label="GENE11"]').exists()).toBe(true);
    expect(wrapper.find('textarea').element.value).toBe('Half an hour of work');

    await openWorkflow('Modify status');
    await answer('Keep editing');
    await buttonIn(page(), 'Cancel').trigger('click');
    await answer('Keep editing');
    expect(wrapper.find('textarea').element.value).toBe('Half an hour of work');

    await selectEntity(22);
    await answer('Discard changes');
    expect(selected().text()).toBe('22');
    expect(wrapper.find('textarea').exists()).toBe(false);
  });

  it('offers a review and a status back after the session expired, for that entity only', async () => {
    serveReads();
    recordWrites(() => ({ status: 401, json: { error: 'Authentication required' } }));
    const texts = () => wrapper.findAll('textarea').map((area) => area.element.value);
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify status and review together');
    const loaded = texts();
    for (const area of wrapper.findAll('textarea'))
      await area.setValue(`Typed: ${area.element.value}`);
    const typed = texts();
    await submit();
    expect(useAuth().isAuthenticated.value).toBe(false);
    expect(makeToast.mock.calls.filter((call) => call[2] === 'warning')).toHaveLength(1);
    wrapper.unmount();

    primeAuth();
    await mountPage();
    await selectEntity(22);
    await openWorkflow('Modify review');
    expect(wrapper.text()).not.toContain('Restore my changes');
    await selectEntity(11);
    await openWorkflow('Modify status and review together');
    expect(texts()).toEqual(loaded);
    const notices = wrapper.findAll('[data-testid="draft-restore-notice"]');
    expect(notices).toHaveLength(2);
    for (const notice of notices) await buttonIn(notice, 'Restore my changes').trigger('click');
    expect(texts()).toEqual(typed);
  });

  it('submits a rename for the entity on screen and never offers the disease picked for another', async () => {
    serveReads();
    const writes = recordWrites();
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Rename disease');
    expect(submitButton().attributes('disabled')).toBeDefined();
    await pick('ontology-select', 'MONDO:9', 'Another disease');

    await selectEntity(22);
    await answer('Discard changes');
    await openWorkflow('Rename disease');
    expect(submitButton().attributes('disabled')).toBeDefined();
    await pick('ontology-select', 'MONDO:7', 'Right disease');
    await submit();

    expect(writes).toHaveLength(1);
    expect(writes[0].body).toMatchObject({
      rename_json: { entity: { entity_id: 22, disease_ontology_id_version: 'MONDO:7' } },
    });
  });

  it('shows why a rename was refused and keeps the workflow open', async () => {
    serveReads();
    const reason = 'The entity has a pending draft. Approve or dismiss it first.';
    const writes = recordWrites(() => ({
      status: 409,
      json: { status: [409], message: [reason] },
    }));
    await mountPage();
    await selectEntity(22);
    await openWorkflow('Rename disease');
    await pick('ontology-select', 'MONDO:7', 'Right disease');
    await submit();

    expect(writes).toHaveLength(1);
    expect(makeToast.mock.calls.at(-1)).toEqual([reason, 'Error', 'danger']);
    expect(submitButton().attributes('disabled')).toBeUndefined();
  });

  it('does not send a replacement entity after "replaced by" was unticked', async () => {
    serveReads();
    const writes = recordWrites();
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Deactivate entity');
    await wrapper.find('#deactivateSwitch').setValue(true);
    await wrapper.find('#replaceSwitch').setValue(true);
    expect(submitButton().attributes('disabled')).toBeDefined();
    await pick('replace-entity-select', '33', 'GENE33');
    expect(submitButton().attributes('disabled')).toBeUndefined();

    await wrapper.find('#replaceSwitch').setValue(false);
    await submit();

    expect(writes).toHaveLength(1);
    expect(writes[0].path).toBe('/api/entity/deactivate');
    expect(JSON.stringify(writes[0].body)).toContain('"entity_id":11');
    expect(JSON.stringify(writes[0].body)).not.toContain('33');
  });

  it('offers no form to save when the entity data failed to load, and recovers on retry', async () => {
    const fail = new Set(['/api/entity/11/status']);
    serveReads(fail);
    const writes = recordWrites();
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify status and review together');

    expect(wrapper.find('[role="alert"]').text()).toContain('could not be loaded');
    expect(submitButton().exists()).toBe(false);

    fail.clear();
    await buttonIn(page(), 'Try again').trigger('click');
    await flushRequests();
    expect(submitButton().attributes('disabled')).toBeUndefined();
    expect(writes).toHaveLength(0);
  });

  it('keeps the form after a partial combined save and retries only the failed part', async () => {
    serveReads();
    let statusFails = true;
    const writes = recordWrites((write) =>
      write.path === '/api/status/create' && statusFails
        ? { status: 500, json: { detail: 'lock wait timeout' } }
        : undefined
    );
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify status and review together');
    const [statusComment, synopsis] = wrapper.findAll('textarea');
    await statusComment.setValue('New status comment');
    await synopsis.setValue('New synopsis');
    await submit();

    expect(writes.map((w) => w.path)).toEqual(['/api/review/create', '/api/status/create']);
    expect(makeToast.mock.calls.map((call) => call[2])).toEqual(['danger']);
    expect(makeToast.mock.calls[0][0]).toContain('The review was saved, but the status was not.');
    expect(wrapper.findAll('textarea')[0].element.value).toBe('New status comment');

    statusFails = false;
    await submit();
    expect(writes.map((w) => w.path).slice(2)).toEqual(['/api/status/create']);
    expect(writes[2].body).toMatchObject({
      status_json: { entity_id: 11, comment: 'New status comment' },
    });
    expect(selected().exists()).toBe(false);
  });

  it('sends one request for a double click and locks the entity search meanwhile', async () => {
    serveReads();
    let release = () => {};
    const wait = new Promise<void>((resolve) => (release = resolve));
    const writes = recordWrites(() => ({ wait }));
    await mountPage();
    await selectEntity(11);
    await openWorkflow('Modify review');
    await wrapper.find('textarea').setValue('Edited once');

    const form = wrapper.find('form');
    void form.trigger('submit');
    void form.trigger('submit');
    await flushRequests();
    expect(writes).toHaveLength(1);
    expect(wrapper.find('input[data-label="GENE11"]').attributes('disabled')).toBeDefined();

    release();
    await flushRequests();
    expect(writes).toHaveLength(1);
  });
});
