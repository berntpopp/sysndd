import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, mount } from '@vue/test-utils';
import { http, HttpResponse } from 'msw';

import '@/plugins/axios';
import '@/api/client';
import { server } from '@/test-utils/mocks/server';
import { flushRequests } from '@/test-utils/flushRequests';
import { primeAuth } from '@/test-utils/primeAuth';
import { BAlert } from 'bootstrap-vue-next';
import ManageAbout from './ManageAbout.vue';

const stubs = {
  AuthenticatedPageShell: { template: '<main><slot /></main>' },
  AdminOperationPanel: { template: '<section><slot name="actions" /><slot /></section>' },
  BButton: { template: '<button><slot /></button>' },
  BCol: { template: '<div><slot /></div>' },
  BContainer: { template: '<div><slot /></div>' },
  BModal: { template: '<div><slot /></div>' },
  BRow: { template: '<div><slot /></div>' },
  BSpinner: { template: '<span />' },
  MarkdownPreview: { template: '<div />' },
  RouterLink: { template: '<a><slot /></a>' },
  SectionList: {
    name: 'SectionList',
    props: ['sections'],
    emits: ['update:sections', 'section-blur'],
    template: '<div data-testid="section-list" />',
  },
};

const sampleSections = [
  {
    section_id: 'welcome',
    title: 'Welcome',
    icon: 'bi-info-circle',
    content: 'Existing content',
    sort_order: 0,
  },
];

const editedSections = [{ ...sampleSections[0], content: 'Edited content' }];

/** A CMS that records every write; the draft was started from version 3. */
function useCmsServer(publish: () => Response | Promise<Response>) {
  const writes: Array<[string, unknown]> = [];
  server.use(
    http.get('*/api/about/draft', () =>
      HttpResponse.json(sampleSections, { headers: { 'X-About-Version': '3' } })
    ),
    http.put('*/api/about/draft', async ({ request }) => {
      writes.push(['draft', await request.json()]);
      return HttpResponse.json({ message: 'saved' });
    }),
    http.post('*/api/about/publish', async ({ request }) => {
      writes.push(['publish', await request.json()]);
      return publish();
    })
  );
  return writes;
}

async function mountPage() {
  const wrapper = mount(ManageAbout, { global: { stubs, components: { BAlert } } });
  const list = () => wrapper.getComponent({ name: 'SectionList' });
  await vi.waitFor(() => list());
  return {
    wrapper,
    list,
    edit: (sections: unknown) => list().vm.$emit('update:sections', sections),
    publish: async () => {
      await (wrapper.vm as unknown as { confirmPublish: () => Promise<void> }).confirmPublish();
      await flushPromises();
    },
  };
}

describe('ManageAbout CMS load/autosave safety', () => {
  beforeEach(() => {
    primeAuth('about-admin-token');
  });
  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('does not write a draft when nothing was edited', async () => {
    const writes = useCmsServer(() => HttpResponse.json({ message: 'ok', version: 4 }));
    const { wrapper, list } = await mountPage();
    list().vm.$emit('section-blur');
    await flushPromises();
    wrapper.unmount();
    await flushRequests();

    expect(writes).toEqual([]);
  });

  it('saves edited sections once, with the version they are based on', async () => {
    const writes = useCmsServer(() => HttpResponse.json({ message: 'ok', version: 4 }));
    const { wrapper, list, edit } = await mountPage();
    edit(editedSections);
    list().vm.$emit('section-blur');
    await flushPromises();
    wrapper.unmount();
    await flushRequests();

    expect(writes).toEqual([['draft', { sections: editedSections, base_version: 3 }]]);
  });

  it('keeps Save Draft and Publish usable while the blur of that click autosaves', async () => {
    let release = () => {};
    const held = new Promise<void>((resolve) => (release = resolve));
    const writes = useCmsServer(() => HttpResponse.json({ message: 'ok', version: 4 }));
    server.use(
      http.put('*/api/about/draft', async ({ request }) => {
        writes.push(['draft', await request.json()]);
        await held;
        return HttpResponse.json({ message: 'saved' });
      })
    );
    const { wrapper, list, edit } = await mountPage();
    const button = (label: string) =>
      wrapper.findAll('button').find((item) => item.text().includes(label))!;
    edit(editedSections);
    await flushPromises();
    // Mouse down: the editor blurs. Mouse up: the click.
    list().vm.$emit('section-blur');
    await vi.waitFor(() => expect(writes).toHaveLength(1));
    expect(button('Save Draft').attributes('disabled')).toBeUndefined();
    expect(button('Publish').attributes('disabled')).toBeUndefined();
    await button('Publish').trigger('click');
    expect((wrapper.vm as unknown as { showPublishModal: boolean }).showPublishModal).toBe(true);

    const published = (
      wrapper.vm as unknown as { confirmPublish: () => Promise<void> }
    ).confirmPublish();
    release();
    await published;
    expect(writes.map(([kind]) => kind)).toEqual(['draft', 'publish']);
    wrapper.unmount();
  });

  it('writes no draft after the text was published', async () => {
    const writes = useCmsServer(() => HttpResponse.json({ message: 'ok', version: 4 }));
    const { wrapper, edit, publish } = await mountPage();
    edit(editedSections);
    await publish();
    expect(wrapper.text()).toContain('Content published successfully!');
    wrapper.unmount();
    await flushRequests();

    expect(writes).toEqual([['publish', { sections: editedSections, base_version: 3 }]]);
  });

  it('writes no draft when the page is left while the publish request runs', async () => {
    let answer: () => void = () => {};
    const writes = useCmsServer(async () => {
      await new Promise<void>((resolve) => (answer = resolve));
      return HttpResponse.json({ message: 'ok', version: 4 });
    });
    const { wrapper, edit, publish } = await mountPage();
    edit(editedSections);
    const published = publish();
    await vi.waitFor(() => expect(writes).toHaveLength(1));
    wrapper.unmount();
    answer();
    await published;
    await flushRequests();

    expect(writes.map(([kind]) => kind)).toEqual(['publish']);
  });

  it('keeps the text when a newer version exists and can load that version', async () => {
    const writes = useCmsServer(() =>
      HttpResponse.json({ error: 'Version 4 was published.', current_version: 4 }, { status: 409 })
    );
    const newer = [{ ...sampleSections[0], content: 'From a colleague' }];
    server.use(
      http.get('*/api/about/published', () =>
        HttpResponse.json(newer, { headers: { 'X-About-Version': '4' } })
      )
    );
    const { wrapper, list, edit, publish } = await mountPage();
    edit(editedSections);
    await publish();

    expect(wrapper.text()).toContain('Version 4 was published.');
    expect(wrapper.text()).not.toContain('Content published successfully!');
    expect(list().props('sections')).toEqual(editedSections);

    await wrapper.get('[data-testid="load-published"]').trigger('click');
    await flushPromises();
    expect(list().props('sections')).toEqual(newer);
    expect(wrapper.text()).not.toContain('Version 4 was published.');

    // The older draft on the server is replaced, otherwise it would return.
    wrapper.unmount();
    await flushRequests();
    expect(writes.at(-1)).toEqual(['draft', { sections: newer, base_version: 4 }]);
  });

  it('shows why a draft could not be saved', async () => {
    useCmsServer(() => HttpResponse.json({}));
    server.use(
      http.put('*/api/about/draft', () =>
        HttpResponse.json({ error: 'Failed to save draft: disk full' }, { status: 500 })
      )
    );
    const { wrapper, list, edit } = await mountPage();
    edit(editedSections);
    list().vm.$emit('section-blur');
    await flushPromises();

    await vi.waitFor(() => expect(wrapper.text()).toContain('disk full'));
    expect(list().props('sections')).toEqual(editedSections);
    await wrapper.get('.btn-close').trigger('click');
    await flushPromises();
    expect(wrapper.text()).not.toContain('disk full');
  });

  it('does not autosave default preview sections when the API returns an empty array', async () => {
    let putCount = 0;
    server.use(
      http.get('*/api/about/draft', () => HttpResponse.json([])),
      http.put('*/api/about/draft', () => {
        putCount += 1;
        return HttpResponse.json({ message: 'saved' });
      })
    );

    const wrapper = mount(ManageAbout, { global: { stubs } });
    await flushRequests();
    wrapper.unmount();
    await flushRequests();

    expect(putCount).toBe(0);
  });
});
