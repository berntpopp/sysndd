import { createPinia, setActivePinia } from 'pinia';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, mount, type VueWrapper } from '@vue/test-utils';
import { defineComponent, h, onMounted, onUnmounted } from 'vue';
import GenomicVisualizationTabs from './GenomicVisualizationTabs.vue';

const getEnsemblStructure = vi.fn();
vi.mock('@/api/external', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/api/external')>()),
  getEnsemblStructure: (...args: unknown[]) => getEnsemblStructure(...args),
}));

const ensembl = (symbol: string) => ({
  source: 'ensembl',
  gene_symbol: symbol,
  gene_id: 'ENSG1',
  chromosome: '1',
  start: 100,
  end: 900,
  strand: 1,
  canonical_transcript: {
    transcript_id: 'ENST1',
    start: 100,
    end: 900,
    biotype: 'protein_coding',
    exons: [{ id: 'e1', start: 100, end: 900 }],
  },
});

const uniprotData = {
  source: 'uniprot',
  gene_symbol: 'FBXO11',
  accession: 'P1',
  protein_name: 'Test',
  protein_length: 100,
  domains: [],
};

/** Stand-in for a heavy plot that records how often it is built and torn down. */
const lifecycle: string[] = [];
function plotStub(name: string, props: string[]) {
  return defineComponent({
    name,
    props,
    setup(stubProps) {
      onMounted(() => lifecycle.push(`${name} mounted`));
      onUnmounted(() => lifecycle.push(`${name} unmounted`));
      return () => h('div', { 'data-plot': name }, JSON.stringify(stubProps));
    },
  });
}

let wrapper: VueWrapper;
function mountTabs(props: Record<string, unknown> = {}) {
  wrapper = mount(GenomicVisualizationTabs, {
    attachTo: document.body,
    props: {
      geneSymbol: 'FBXO11',
      clinvarVariants: [],
      clinvarLoading: false,
      clinvarError: null,
      uniprotData: null,
      uniprotLoading: false,
      uniprotError: null,
      alphafoldPdbUrl: null,
      alphafoldLoading: false,
      alphafoldError: null,
      ...props,
    } as never,
    global: {
      stubs: {
        ProteinDomainLollipopPlot: plotStub('protein', ['geneSymbol']),
        ProteinLollipopSkeleton: true,
        GeneStructurePlotWithVariants: plotStub('structure', ['geneSymbol']),
        ProteinStructure3D: plotStub('3d', ['geneSymbol']),
      },
    },
  });
  return wrapper;
}

async function openTab(title: string) {
  await wrapper
    .findAll('button.nav-link')
    .find((button) => button.text().includes(title))!
    .trigger('click');
  await flushPromises();
}
const activePane = () => wrapper.find('.tab-pane.active');

beforeEach(() => {
  setActivePinia(createPinia());
  getEnsemblStructure.mockReset();
  lifecycle.length = 0;
});
afterEach(() => wrapper.unmount());

describe('GenomicVisualizationTabs', () => {
  it('fetches the gene structure once, and only when its tab opens', async () => {
    getEnsemblStructure.mockResolvedValue(ensembl('FBXO11'));
    const w = mountTabs();
    await flushPromises();
    expect(getEnsemblStructure).not.toHaveBeenCalled();

    await openTab('Gene Structure');
    await openTab('Protein View');
    await openTab('Gene Structure');

    expect(getEnsemblStructure).toHaveBeenCalledTimes(1);
    expect(w.find('[data-plot="structure"]').exists()).toBe(true);
  });

  it('fetches the new gene when the symbol changes while the old fetch is in flight', async () => {
    const pending: Record<string, (v: unknown) => void> = {};
    getEnsemblStructure.mockImplementation(
      (symbol: string) => new Promise((r) => (pending[symbol] = r))
    );
    const w = mountTabs();
    await openTab('Gene Structure');
    await w.setProps({ geneSymbol: 'ARID1B' } as never);
    await flushPromises();
    expect(getEnsemblStructure).toHaveBeenLastCalledWith('ARID1B', expect.anything());
    // The stale FBXO11 response must not land on the ARID1B page.
    pending.FBXO11(ensembl('FBXO11'));
    await flushPromises();
    expect(getEnsemblStructure).toHaveBeenCalledTimes(2);
    expect(w.find('[data-plot="structure"]').exists()).toBe(false);
  });

  it('keeps each plot, with its zoom and filters, while other tabs are open', async () => {
    getEnsemblStructure.mockResolvedValue(ensembl('FBXO11'));
    mountTabs({ alphafoldPdbUrl: 'https://example.org/model.pdb' });
    await openTab('Gene Structure');
    await openTab('3D Structure');
    await openTab('Protein View');
    await openTab('Gene Structure');
    await openTab('3D Structure');

    expect(lifecycle).toEqual(['protein mounted', 'structure mounted', '3d mounted']);
  });

  it('builds new plots for a new gene', async () => {
    const w = mountTabs({ alphafoldPdbUrl: 'https://example.org/model.pdb' });
    await openTab('3D Structure');
    await w.setProps({ geneSymbol: 'ARID1B' } as never);
    await flushPromises();
    expect(lifecycle.filter((entry) => entry.startsWith('3d'))).toEqual([
      '3d mounted',
      '3d unmounted',
      '3d mounted',
    ]);
  });

  it('shows variant counts with a thousands separator', async () => {
    const w = mountTabs();
    await w.setProps({
      clinvarVariants: Array.from({ length: 1934 }, () => ({})) as never,
    } as never);
    expect(w.text()).toContain('1,934 variants');
    expect(w.text()).not.toContain('1.9K');
  });

  describe('when a provider cannot be reached', () => {
    it('offers a retry for the gene structure, apart from "no data"', async () => {
      getEnsemblStructure.mockRejectedValueOnce(new Error('503'));
      const w = mountTabs();
      await openTab('Gene Structure');
      expect(activePane().text()).toContain('could not be loaded from Ensembl');
      expect(activePane().text()).not.toContain('No gene structure data available');

      getEnsemblStructure.mockResolvedValueOnce(ensembl('FBXO11'));
      await activePane().find('[role="alert"] button').trigger('click');
      await flushPromises();
      expect(w.find('[data-plot="structure"]').exists()).toBe(true);
      expect(activePane().find('[role="alert"]').exists()).toBe(false);
    });

    it('says "no data" when Ensembl does not know the gene', async () => {
      getEnsemblStructure.mockResolvedValue({ found: false });
      mountTabs();
      await openTab('Gene Structure');
      expect(activePane().text()).toContain('No gene structure data available');
      expect(activePane().find('[role="alert"]').exists()).toBe(false);
    });

    it('reports the protein view as failed when both of its sources fail', async () => {
      const w = mountTabs({ clinvarVariants: null, clinvarError: '503', uniprotError: '503' });
      await flushPromises();
      expect(activePane().text()).toContain('could not be loaded');
      expect(activePane().text()).not.toContain('No protein domain');
      await activePane().find('button').trigger('click');
      expect(w.emitted('retry')).toHaveLength(1);
    });

    it('does not pass off missing ClinVar data as zero variants', async () => {
      mountTabs({ clinvarVariants: null, clinvarError: '503', uniprotData });
      await flushPromises();
      expect(activePane().find('[data-plot="protein"]').exists()).toBe(true);
      expect(activePane().text()).toContain('ClinVar variants could not be loaded');
    });

    it('keeps quiet about a failed background refresh while there is data to show', async () => {
      mountTabs({ clinvarError: '503', uniprotData });
      await flushPromises();
      expect(activePane().find('[data-plot="protein"]').exists()).toBe(true);
      expect(activePane().find('[role="alert"]').exists()).toBe(false);
    });

    it('offers a retry for the AlphaFold structure', async () => {
      const w = mountTabs({ alphafoldError: '503' });
      await openTab('3D Structure');
      expect(activePane().text()).toContain('AlphaFold structure could not be loaded');
      await activePane().find('[role="alert"] button').trigger('click');
      expect(w.emitted('retry')).toHaveLength(1);
    });
  });
});
