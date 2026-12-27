import { afterEach, describe, expect, it, vi } from 'vitest';
import { mount, type VueWrapper } from '@vue/test-utils';
import GeneStructurePlotWithVariants from './GeneStructurePlotWithVariants.vue';
import { processEnsemblResponse } from '@/types/ensembl';
import type { GenomicVariant } from './genomicVisualizationData';

const makeToast = vi.fn();
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));
vi.mock('@/utils/svgToPng', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/utils/svgToPng')>()),
  svgToCanvas: () => Promise.reject(new Error('blocked')),
}));

const geneData = processEnsemblResponse({
  source: 'ensembl',
  gene_symbol: 'TEST',
  gene_id: 'ENSG00000000001',
  chromosome: '1',
  start: 1000,
  end: 9000,
  strand: -1,
  canonical_transcript: {
    transcript_id: 'ENST00000000001',
    start: 1000,
    end: 9000,
    biotype: 'protein_coding',
    exons: [
      { id: 'e2', start: 1000, end: 2000 },
      { id: 'e1', start: 8000, end: 9000 },
    ],
    cds_start: 1500,
    cds_end: 9000,
  },
});

function variant(overrides: Partial<GenomicVariant> = {}): GenomicVariant {
  return {
    genomicPosition: 5000,
    positionSource: 'reported',
    proteinHGVS: 'p.Lys4Glu',
    codingHGVS: 'c.10A>G',
    classification: 'Pathogenic',
    goldStars: 1,
    reviewStatus: 'criteria provided',
    clinvarId: '7',
    variantId: '1-5000-A-G',
    majorConsequence: 'missense_variant',
    conditions: [],
    mondoIds: [],
    omimIds: [],
    ...overrides,
  };
}

let wrapper: VueWrapper;
function mountPlot(variants: GenomicVariant[], unplacedCount = 0) {
  wrapper = mount(GeneStructurePlotWithVariants, {
    props: { geneData, variants, geneSymbol: 'TEST', unplacedCount },
  });
  return wrapper;
}
afterEach(() => wrapper.unmount());

describe('GeneStructurePlotWithVariants', () => {
  it('draws a variant at its position, inside an intron too', () => {
    const w = mountPlot([variant()]);
    // The plot is 740 units wide for 1000..9000, so the midpoint is 370.
    expect(w.find('.variant-marker').attributes('transform')).toMatch(/^translate\(370,/);
  });

  it('draws the coding part of an exon thick on its thin UTR bar', () => {
    const w = mountPlot([]);
    const bars = w
      .findAll('rect.exon')
      .map((r) => [r.classes()[1], Number(r.attributes('height'))]);
    expect(bars).toEqual([
      ['exon--utr', 7],
      ['exon--coding', 12],
      ['exon--coding', 12],
    ]);
  });

  it('redraws only the markers when a filter changes', async () => {
    const w = mountPlot([variant(), variant({ classification: 'Benign', variantId: 'b' })]);
    const svg = w.find('svg').element;
    const exon = w.find('rect.exon').element;
    expect(w.findAll('.variant-marker')).toHaveLength(1);

    await w.find('[aria-label="Toggle Benign variants"]').trigger('click');

    expect(w.findAll('.variant-marker')).toHaveLength(2);
    expect(w.find('svg').element).toBe(svg);
    expect(w.find('rect.exon').element).toBe(exon);
  });

  it('shows names from the source as text, not as markup', async () => {
    const w = mountPlot([
      variant({ proteinHGVS: '<img src=x onerror=alert(1)>', reviewStatus: 'a <b>b</b>' }),
    ]);
    await w.find('.variant-marker').trigger('mouseover');
    const tooltip = w.find('.gene-tooltip');
    expect(tooltip.text()).toContain('<img src=x onerror=alert(1)>');
    expect(tooltip.text()).toContain('a <b>b</b>');
    expect(tooltip.find('img').exists()).toBe(false);
    expect(tooltip.find('b').exists()).toBe(false);
  });

  it('keeps a pinned variant tooltip while the pointer crosses an exon', async () => {
    const w = mountPlot([variant()]);
    await w.find('.variant-marker').trigger('click');
    await w.find('rect.exon').trigger('mouseover');
    expect(w.find('.gene-tooltip').text()).toContain('p.Lys4Glu');
    expect(w.find('.gene-tooltip').text()).toContain('View in ClinVar');
  });

  it('says which positions are estimated and how many variants are not drawn', async () => {
    const w = mountPlot([variant(), variant({ positionSource: 'estimated', variantId: 'e' })], 3);
    expect(w.find('.position-note').text()).toBe(
      '1 of 2 positions are estimated from the variant name. ' +
        '3 variants are not shown (no usable genomic position).'
    );
    await w.findAll('.variant-marker')[1].trigger('mouseover');
    expect(w.find('.gene-tooltip').text()).toContain('5,000 (estimated from the variant name)');

    await w.setProps({ variants: [variant()], unplacedCount: 0 });
    expect(w.find('.position-note').exists()).toBe(false);
  });

  it('tells the user when the PNG cannot be created', async () => {
    const w = mountPlot([]);
    await w.find('[title="Download as PNG"]').trigger('click');
    await vi.waitFor(() =>
      expect(makeToast).toHaveBeenCalledWith(
        expect.stringContaining('PNG could not be created'),
        'Download failed',
        'danger'
      )
    );
  });
});
