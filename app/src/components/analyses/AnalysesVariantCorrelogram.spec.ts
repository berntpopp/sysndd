import { flushPromises, mount } from '@vue/test-utils';
import { describe, expect, it, vi } from 'vitest';
import AnalysesVariantCorrelogram from './AnalysesVariantCorrelogram.vue';

// The longest name of the variation categories.
const { LONGEST } = vi.hoisted(() => ({ LONGEST: 'effect on protein subcellular localization' }));

vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: vi.fn() }) }));
vi.mock('@/api/variant', () => ({
  getVariantCorrelation: async () => [{ x: LONGEST, y: LONGEST, value: 1 }],
}));

describe('AnalysesVariantCorrelogram', () => {
  it('leaves room for the longest category name on both axes', async () => {
    const wrapper = mount(AnalysesVariantCorrelogram, {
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

    const svg = wrapper.get('#matrix-svg');
    const [left, top] = svg.get('g').attributes('transform')!.match(/\d+/g)!.map(Number);
    const plotHeight = Number(svg.get('rect').attributes('height')) / 0.98; // band padding
    const bottom = Number(svg.attributes('viewBox')!.split(' ')[3]) - top - plotHeight;
    // 12 px sans-serif takes about 5.2 px per character here, plus tick and gap.
    const needed = LONGEST.length * 5.2 + 12;
    expect(left).toBeGreaterThanOrEqual(needed);
    expect(bottom).toBeGreaterThanOrEqual(needed);
    wrapper.unmount();
  });
});
