import { flushPromises, mount } from '@vue/test-utils';
import { describe, expect, it, vi } from 'vitest';
import PubtatorNDDStats from './PubtatorNDDStats.vue';

// 2,400 genes: more than one former 2,000-row page, the most published one ranked last
// by enrichment.
const genes = Array.from({ length: 2400 }, (_, i) => ({
  gene_symbol: `GENE${i}`,
  publication_count: i === 2399 ? 500 : 1 + (i % 20),
  is_novel: i % 2,
  hgnc_id: `HGNC:${i}`,
}));

/** Order and page like the endpoint, whose default order is by enrichment. */
const listPubtatorGenes = vi.hoisted(() => vi.fn());
vi.mock('@/api/publication', () => ({ listPubtatorGenes }));
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: vi.fn() }) }));
vi.mock('vue-router', () => ({ useRouter: () => ({ push: vi.fn() }) }));

describe('PubtatorNDDStats', () => {
  it('describes all genes when there are more than fit on one page', async () => {
    listPubtatorGenes.mockImplementation(async ({ sort, page_size }: Record<string, string>) => {
      const rows =
        sort === '-publication_count'
          ? [...genes].sort((a, b) => b.publication_count - a.publication_count)
          : genes;
      return { data: page_size === 'all' ? rows : rows.slice(0, Number(page_size)) };
    });
    const wrapper = mount(PubtatorNDDStats, {
      attachTo: document.body,
      global: { stubs: { InlineHelpBadge: true, BPopover: true } },
    });
    await flushPromises();

    const cards = wrapper.findAll('.summary-card-body').map((card) => card.find('p').text());
    expect(cards).toEqual(['2,400', '1,200', '1,200']);
    expect(wrapper.find('.x-axis text').text()).toBe('GENE2399');
    wrapper.unmount();
  });
});
