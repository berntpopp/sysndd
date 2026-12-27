import { flushPromises, mount } from '@vue/test-utils';
import type { Component } from 'vue';
import { describe, expect, it, vi } from 'vitest';
import AnalysesCurationMatrixPlot from './AnalysesCurationMatrixPlot.vue';
import AnalysesPhenotypeCorrelogram from './AnalysesPhenotypeCorrelogram.vue';
import AnalysesPhenotypeCounts from './AnalysesPhenotypeCounts.vue';
import AnalysesPhenotypeFunctionalCorrelation from './AnalysesPhenotypeFunctionalCorrelation.vue';
import AnalysesVariantCorrelogram from './AnalysesVariantCorrelogram.vue';
import AnalysesVariantCounts from './AnalysesVariantCounts.vue';

// A term as a curator could store it, with markup and an ampersand.
const { TERM } = vi.hoisted(() => ({ TERM: 'Head & neck <img src="x"> <5th centile' }));
const cell = vi.hoisted(() => ({ x: TERM, y: TERM, value: 1 }));

vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: vi.fn() }) }));
vi.mock('@/api/phenotype', () => ({
  getPhenotypeCount: async () => [{ HPO_term: TERM, phenotype_id: 'HP:0000001', count: 3 }],
  getPhenotypeCorrelation: async () => [cell],
}));
vi.mock('@/api/variant', () => ({
  getVariantCounts: async () => [{ variant_name: TERM, vario_id: 'VariO:0001', count: 3 }],
  getVariantCorrelation: async () => [cell],
}));
vi.mock('@/api/comparisons', () => ({ getSimilarity: async () => [cell] }));
vi.mock('@/api/analysis', () => ({
  isSnapshotPreparingError: () => false,
  getPhenotypeFunctionalCorrelation: async () => ({
    correlation_matrix: [],
    correlation_melted: [cell],
  }),
}));
vi.mock('vue-router', async (original) => ({
  ...(await original<typeof import('vue-router')>()),
  useRouter: () => ({ push: vi.fn() }),
}));

describe('chart tooltips', () => {
  it.each<[string, Component, string]>([
    ['phenotype counts', AnalysesPhenotypeCounts, 'svg a rect'],
    ['variant counts', AnalysesVariantCounts, 'svg a rect'],
    ['phenotype correlogram', AnalysesPhenotypeCorrelogram, '#matrix-svg rect'],
    ['variant correlogram', AnalysesVariantCorrelogram, '#matrix-svg rect'],
    ['curation matrix', AnalysesCurationMatrixPlot, '#matrix-svg rect'],
    [
      'phenotype and functional clusters',
      AnalysesPhenotypeFunctionalCorrelation,
      '#pheno-func-corr-svg rect',
    ],
  ])('%s: shows a database term as text', async (_name, chart, mark) => {
    const wrapper = mount(chart as never, {
      attachTo: document.body,
      global: {
        stubs: {
          AnalysisPanel: { template: '<section><slot /></section>' },
          DownloadImageButtons: true,
          InlineHelpBadge: true,
          BPopover: true,
          ColorLegend: true,
          BSpinner: true,
        },
      },
    });
    await flushPromises();
    wrapper.get(mark).element.dispatchEvent(new MouseEvent('mousemove'));

    const tooltip = wrapper.get('.tooltip');
    expect(tooltip.text()).toContain(TERM);
    expect(tooltip.find('img').exists()).toBe(false);
    wrapper.unmount();
  });
});
