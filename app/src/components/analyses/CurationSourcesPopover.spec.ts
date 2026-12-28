import { flushPromises, mount } from '@vue/test-utils';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import CurationSourcesPopover from './CurationSourcesPopover.vue';
import { getComparisonsSources } from '@/api/comparisons';

vi.mock('@/api/comparisons', () => ({
  getComparisonsSources: vi.fn(),
}));

describe('CurationSourcesPopover', () => {
  beforeEach(() => {
    vi.mocked(getComparisonsSources).mockReset();
  });

  it('renders safe http(s) source links and drops javascript:/data: URLs', async () => {
    vi.mocked(getComparisonsSources).mockResolvedValue({
      sources: [
        {
          name: 'panelapp',
          label: 'PanelApp',
          url: 'https://panelapp.genomicsengland.co.uk/',
          last_updated: '2026-05-01',
        },
        {
          name: 'bad-js',
          label: 'BadJS',
          url: 'javascript:alert(1)',
          last_updated: '2026-05-01',
        },
        {
          name: 'bad-data',
          label: 'BadData',
          url: 'data:text/html,<h1>xss</h1>',
          last_updated: '2026-05-01',
        },
      ],
      last_full_refresh: '2026-05-01',
    } as never);

    const wrapper = mount(CurationSourcesPopover, {
      global: {
        stubs: {
          BPopover: { template: '<div><slot name="title" /><slot /></div>' },
        },
      },
    });
    await flushPromises();

    const hrefs = wrapper.findAll('a').map((a) => a.attributes('href'));
    expect(hrefs).toEqual(['https://panelapp.genomicsengland.co.uk/']);
  });
});
