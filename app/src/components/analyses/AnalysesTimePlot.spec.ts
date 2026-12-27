import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { afterAll, afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import AnalysesTimePlot from './AnalysesTimePlot.vue';

const { getEntitiesOverTime, makeToast } = vi.hoisted(() => ({
  getEntitiesOverTime: vi.fn(),
  makeToast: vi.fn(),
}));
vi.mock('@/api/statistics', () => ({ getEntitiesOverTime }));
vi.mock('@/composables', () => ({ useToast: () => ({ makeToast }), useText: () => ({}) }));

const response = (group: string) => ({
  data: [
    {
      group,
      values: [
        { entry_date: '2025-02-01', cumulative_count: 1 },
        { entry_date: '2025-03-01', cumulative_count: 2 },
      ],
    },
  ],
  meta: [{ max_cumulative_count: 2 }],
});

// eslint-disable-next-line @typescript-eslint/no-explicit-any
let wrapper: VueWrapper<any>;
async function mountPlot() {
  wrapper = mount(AnalysesTimePlot, {
    attachTo: document.body,
    global: { stubs: { DownloadImageButtons: true, InlineHelpBadge: true, BPopover: true } },
  });
  await flushPromises();
}
const links = () => wrapper.findAll('#my_dataviz a').map((a) => a.attributes('href'));

const originalTimeZone = process.env.TZ;
beforeEach(() => {
  getEntitiesOverTime.mockReset().mockResolvedValue(response('Definitive'));
  makeToast.mockReset();
});
afterEach(() => wrapper.unmount());
afterAll(() => {
  process.env.TZ = originalTimeZone;
});

describe('AnalysesTimePlot', () => {
  it.each(['UTC', 'Europe/Berlin', 'America/New_York'])(
    'links a point to everything entered in its month, for a reader in %s',
    async (timeZone) => {
      process.env.TZ = timeZone;
      expect(Intl.DateTimeFormat().resolvedOptions().timeZone).toBe(timeZone);
      await mountPlot();
      expect(links()[1]).toContain('lessThan(entry_date,2025-04-01)');
      expect(wrapper.vm.getNextMonthFirstDay('2024-12-01')).toBe('2025-01-01');
    }
  );

  it('ignores an older response that arrives after a newer selection', async () => {
    await mountPlot();
    const pending: Array<(value: unknown) => void> = [];
    getEntitiesOverTime.mockImplementation(() => new Promise((resolve) => pending.push(resolve)));

    wrapper.vm.selected_aggregate = 'symbol';
    await flushPromises();
    wrapper.vm.selected_group = 'inheritance_filter';
    await flushPromises();
    expect(pending).toHaveLength(2);

    pending[1](response('Autosomal dominant'));
    await flushPromises();
    pending[0](response('Definitive'));
    await flushPromises();

    expect(links()[0]).toContain('Autosomal dominant inheritance');
    expect(wrapper.text()).not.toContain('Definitive');
  });

  it('loads once when a new aggregation also resets the grouping', async () => {
    await mountPlot();
    wrapper.vm.selected_group = 'inheritance_filter';
    await flushPromises();
    getEntitiesOverTime.mockClear();

    wrapper.vm.selected_aggregate = 'symbol';
    await flushPromises();
    expect(getEntitiesOverTime).toHaveBeenCalledTimes(1);
    expect(getEntitiesOverTime).toHaveBeenLastCalledWith(
      expect.objectContaining({ aggregate: 'symbol', group: 'category' })
    );
  });

  it('keeps one tooltip however often the plot is redrawn', async () => {
    await mountPlot();
    wrapper.vm.generateGraph();
    wrapper.vm.generateGraph();
    expect(wrapper.findAll('#my_dataviz .tooltip')).toHaveLength(1);
    expect(wrapper.findAll('#my_dataviz svg')).toHaveLength(1);
  });

  it('replaces the plot of the previous selection by an error when the switch fails', async () => {
    await mountPlot();
    getEntitiesOverTime.mockRejectedValueOnce(new Error('503'));
    wrapper.vm.selected_group = 'inheritance_filter';
    await flushPromises();
    expect(links()).toEqual([]);
    expect(wrapper.get('[role="alert"]').text()).toContain('could not be loaded');

    getEntitiesOverTime.mockResolvedValueOnce(response('Autosomal dominant'));
    await wrapper.get('[role="alert"] button').trigger('click');
    await flushPromises();
    expect(wrapper.find('[role="alert"]').exists()).toBe(false);
    expect(links()[0]).toContain('Autosomal dominant inheritance');
  });

  it('shows no error for a request that no longer matters', async () => {
    let reject!: (error: Error) => void;
    getEntitiesOverTime.mockImplementation(() => new Promise((_, r) => (reject = r)));
    await mountPlot();
    wrapper.unmount();
    reject(new Error('late'));
    await flushPromises();
    expect(makeToast).not.toHaveBeenCalled();
  });
});
