// app/src/test-utils/curationFlow.ts
/**
 * Harness for curation flow specs: mount the real view with its real forms and
 * composables, click what a curator clicks, and assert the request that leaves
 * the app (target and body) plus what is still on screen afterwards.
 *
 * Only the Bootstrap primitives are stubbed. `BModalStub` follows BModal's hide
 * contract (BootstrapVueNext 1.x): a click emits the trigger event and then
 * `hide`, and preventing either one keeps the modal open. Specs that call the
 * submit handler directly cannot see a modal that closes on a failed save.
 */

import { defineComponent, h, ref } from 'vue';
import { http, HttpResponse, type JsonBodyType } from 'msw';
import type { VueWrapper } from '@vue/test-utils';
import { server } from './mocks/server';
import { bootstrapStubs } from './mount-helpers';

type Trigger = 'ok' | 'cancel' | 'close';

export const BModalStub = defineComponent({
  name: 'BModal',
  inheritAttrs: false,
  props: {
    id: { type: String, default: '' },
    title: { type: String, default: '' },
    okTitle: { type: String, default: 'OK' },
    busy: Boolean,
    okDisabled: Boolean,
    cancelDisabled: Boolean,
    modelValue: { type: Boolean, default: undefined },
  },
  emits: ['show', 'ok', 'cancel', 'close', 'hide', 'hidden', 'update:modelValue'],
  setup(props, { emit, slots, expose }) {
    const opened = ref(false);
    const isOpen = (): boolean =>
      props.modelValue === undefined ? opened.value : props.modelValue;
    const setOpen = (value: boolean): void => {
      opened.value = value;
      emit('update:modelValue', value);
    };

    const show = (): void => {
      emit('show', {});
      setOpen(true);
    };
    const hide = (trigger?: Trigger): void => {
      if (!isOpen()) return;
      let prevented = false;
      const event = { trigger, preventDefault: () => (prevented = true) };
      if (trigger) emit(trigger, event);
      if (!isOpen()) return;
      emit('hide', event);
      if (prevented) return;
      setOpen(false);
      emit('hidden', event);
    };
    expose({ show, hide });

    return () => {
      if (!isOpen()) return null;
      const controls = { ok: () => hide('ok'), cancel: () => hide('cancel') };
      return h('div', { role: 'dialog', 'data-modal': props.id }, [
        slots.title?.(controls) ?? props.title,
        h('button', { type: 'button', class: 'btn-close', onClick: () => hide('close') }),
        slots.default?.(controls),
        slots.footer?.(controls) ?? [
          h(
            'button',
            {
              'data-role': 'cancel',
              disabled: props.busy || props.cancelDisabled,
              onClick: controls.cancel,
            },
            'Cancel'
          ),
          h(
            'button',
            { 'data-role': 'ok', disabled: props.busy || props.okDisabled, onClick: controls.ok },
            props.okTitle
          ),
        ],
      ]);
    };
  },
});

const passthrough = (tag = 'div') => ({ template: `<${tag}><slot /></${tag}>` });

/** Form controls that write back, so a spec types into the DOM like a curator. */
export const flowStubs = {
  ...bootstrapStubs,
  BModal: BModalStub,
  BFormTextarea: {
    props: ['modelValue'],
    emits: ['update:modelValue'],
    template:
      '<textarea :value="modelValue" @input="$emit(\'update:modelValue\', $event.target.value)"></textarea>',
  },
  BFormInput: {
    props: ['modelValue'],
    emits: ['update:modelValue'],
    template:
      '<input :value="modelValue" @input="$emit(\'update:modelValue\', $event.target.value)" />',
  },
  BFormCheckbox: {
    props: ['modelValue'],
    emits: ['update:modelValue'],
    template:
      '<label><input type="checkbox" v-bind="$attrs" :checked="modelValue" @change="$emit(\'update:modelValue\', $event.target.checked)" /><slot /></label>',
    inheritAttrs: false,
  },
  BFormSelect: {
    props: ['modelValue', 'options'],
    emits: ['update:modelValue'],
    template:
      '<select :value="modelValue" @change="$emit(\'update:modelValue\', Number($event.target.value) || $event.target.value)"><slot name="first" /><option v-for="o in options" :key="o.value" :value="o.value">{{ o.text }}</option></select>',
  },
  BFormSelectOption: passthrough('option'),
  BFormGroup: { template: '<div><slot name="label" /><slot /></div>' },
  BFormTags: { props: ['modelValue'], template: '<div class="tags">{{ modelValue }}</div>' },
  BFormTag: passthrough('span'),
  BForm: passthrough('form'),
  BOverlay: passthrough(),
  BInputGroup: passthrough(),
  BInputGroupText: passthrough('span'),
  BCard: { template: '<div><slot name="header" /><slot /></div>' },
  BSpinner: { template: '<span class="spinner" />' },
  BBadge: passthrough('span'),
  BPopover: { template: '<span />' },
  BPagination: { template: '<nav />' },
  BTable: { template: '<table />' },
  TreeMultiSelect: { props: ['modelValue'], template: '<div class="tree-select" />' },
  EntityBadge: {
    props: ['entityId'],
    template: '<span class="entity-badge">{{ entityId }}</span>',
  },
  GeneBadge: { props: ['symbol'], template: '<span class="gene-badge">{{ symbol }}</span>' },
  DiseaseBadge: { template: '<span />' },
  InheritanceBadge: { template: '<span />' },
  CategoryIcon: { template: '<span />' },
  NddIcon: { template: '<span />' },
  IconLegend: { template: '<div />' },
  AriaLiveRegion: { template: '<div />' },
  AuthenticatedPageShell: passthrough(),
};

export interface RecordedWrite {
  method: string;
  path: string;
  query: Record<string, string>;
  body: unknown;
}

type WriteReply = { status?: number; json?: JsonBodyType; wait?: Promise<unknown> };

/**
 * Records every PUT/POST/DELETE. `reply` decides the answer (default: 200 and
 * an empty object); a pending `wait` keeps the request in flight.
 */
export function recordWrites(
  reply: (write: RecordedWrite, index: number) => WriteReply | undefined = () => undefined
): RecordedWrite[] {
  const writes: RecordedWrite[] = [];
  const handler = async ({ request }: { request: Request }) => {
    const url = new URL(request.url);
    const text = await request.text();
    const write: RecordedWrite = {
      method: request.method,
      path: url.pathname,
      query: Object.fromEntries(url.searchParams),
      body: text ? JSON.parse(text) : undefined,
    };
    writes.push(write);
    const answer = reply(write, writes.length - 1) ?? {};
    await answer.wait;
    return HttpResponse.json(answer.json ?? {}, { status: answer.status ?? 200 });
  };
  server.use(
    http.put('*/api/*', handler),
    http.post('*/api/*', handler),
    http.delete('*/api/*', handler)
  );
  return writes;
}

/** The open dialog with this id, or undefined when it is closed. */
export function dialog(wrapper: VueWrapper, id: string) {
  const found = wrapper.find(`[role="dialog"][data-modal="${id}"]`);
  return found.exists() ? found : undefined;
}

/** The button inside an element whose label contains `label`. */
export function buttonIn(scope: ReturnType<VueWrapper['find']>, label: string) {
  const match = scope.findAll('button').find((button) => button.text().includes(label));
  if (!match) throw new Error(`No button "${label}" in: ${scope.text()}`);
  return match;
}
