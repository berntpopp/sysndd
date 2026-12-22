import { flushPromises, mount } from '@vue/test-utils';
import { describe, expect, it, vi } from 'vitest';
import PublicationsNDDTimePlot from './PublicationsNDDTimePlot.vue';

const getPublicationStats = vi.hoisted(() => vi.fn());
vi.mock('@/api/statistics', () => ({ getPublicationStats }));
vi.mock('@/composables', () => ({ useToast: () => ({ makeToast: vi.fn() }), useText: () => ({}) }));

const years = (count: number) => ({
  publication_date_aggregated: Array.from({ length: count }, (_, i) => ({
    Publication_date: `${2000 + i}-01-01`,
    count: i + 1,
  })),
});

describe('PublicationsNDDTimePlot', () => {
  it('keeps the newest time unit when an older request ends later', async () => {
    const pending: Array<(value: unknown) => void> = [];
    getPublicationStats.mockImplementation(() => new Promise((resolve) => pending.push(resolve)));
    const wrapper = mount(PublicationsNDDTimePlot, { attachTo: document.body });
    wrapper.vm.loadData();
    expect(pending).toHaveLength(2);

    pending[1](years(3));
    await flushPromises();
    pending[0](years(8));
    await flushPromises();

    expect(wrapper.vm.statsData).toEqual(years(3));
    expect(wrapper.vm.loading).toBe(false);
    wrapper.unmount();
  });
});
