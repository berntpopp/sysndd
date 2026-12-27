import { afterEach, describe, expect, it, vi } from 'vitest';
import { mount, type VueWrapper } from '@vue/test-utils';
import { nextTick } from 'vue';
import ProteinDomainLollipopPlot from './ProteinDomainLollipopPlot.vue';
import type { ProcessedVariant, ProteinPlotData } from '@/types/protein';

const makeToast = vi.fn();
vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast }) }));
vi.mock('@/utils/svgToPng', async (importOriginal) => ({
  ...(await importOriginal<typeof import('@/utils/svgToPng')>()),
  svgToCanvas: () => Promise.reject(new Error('blocked')),
}));

function variant(overrides: Partial<ProcessedVariant> = {}): ProcessedVariant {
  return {
    proteinPosition: 50,
    proteinHGVS: 'p.Lys50Glu',
    codingHGVS: 'c.148A>G',
    classification: 'Pathogenic',
    goldStars: 1,
    reviewStatus: 'criteria provided',
    clinvarId: '7',
    variantId: '1-1-A-G',
    majorConsequence: 'missense_variant',
    isSpliceVariant: false,
    inGnomad: false,
    conditions: ['A condition'],
    ...overrides,
  } as ProcessedVariant;
}

let wrapper: VueWrapper;
async function mountPlot(data: Partial<ProteinPlotData> = {}) {
  wrapper = mount(ProteinDomainLollipopPlot, {
    attachTo: document.body,
    props: {
      geneSymbol: 'TEST',
      data: {
        proteinLength: 100,
        proteinName: 'Test',
        accession: 'P1',
        domains: [{ type: 'DOMAIN', description: 'Kinase', begin: 10, end: 30 }],
        variants: [variant()],
        ...data,
      } as ProteinPlotData,
    },
  });
  await nextTick(); // the plot is drawn once its container exists
  return wrapper;
}
afterEach(() => wrapper.unmount());

const tooltip = () => wrapper.find('.lollipop-tooltip');

describe('ProteinDomainLollipopPlot', () => {
  it('shows provider text in tooltips as text, not as markup', async () => {
    const markup = '<img src=x onerror=alert(1)>';
    const w = await mountPlot({
      domains: [{ type: markup, description: markup, begin: 10, end: 30 }],
      variants: [
        variant({
          proteinHGVS: markup,
          codingHGVS: markup,
          reviewStatus: markup,
          conditions: [markup],
          majorConsequence: markup,
        }),
      ],
    } as Partial<ProteinPlotData>);

    await w.find('rect.domain').trigger('mouseover');
    expect(tooltip().text()).toContain(markup);
    expect(tooltip().find('img').exists()).toBe(false);

    await w.find('path.marker').trigger('mouseover');
    expect(tooltip().text()).toContain(markup);
    expect(tooltip().find('img').exists()).toBe(false);
  });

  it('keeps a pinned variant tooltip while the pointer crosses a domain', async () => {
    const w = await mountPlot();
    await w.find('path.marker').trigger('click');
    await w.find('rect.domain').trigger('mouseover');
    expect(tooltip().text()).toContain('p.Lys50Glu');
    expect(tooltip().text()).not.toContain('Kinase');
  });

  it('unpins the tooltip when a filter redraws the markers', async () => {
    const w = await mountPlot();
    await w.find('path.marker').trigger('click');
    expect((tooltip().element as HTMLElement).style.opacity).toBe('1');
    await w.find('[aria-label^="Toggle Pathogenic"]').trigger('click');
    expect(w.find('path.marker').exists()).toBe(false);
    expect((tooltip().element as HTMLElement).style.opacity).toBe('0');
  });

  it('draws the plot once per change', async () => {
    const w = await mountPlot();
    let draws = 0;
    const observer = new MutationObserver((records) => {
      for (const { addedNodes } of records) {
        addedNodes.forEach((node) => {
          if ((node as Element).classList?.contains('domains')) draws += 1;
        });
      }
    });
    observer.observe(w.find('.main-group').element, { childList: true });

    // Drag over the middle of the plot to zoom in. d3 follows the drag on the event's
    // view, which jsdom does not accept as a constructor option here.
    const drag = (type: string, target: EventTarget, clientX: number) => {
      const event = new MouseEvent(type, { clientX, clientY: 20, bubbles: true });
      Object.defineProperty(event, 'view', { value: window });
      target.dispatchEvent(event);
    };
    drag('mousedown', w.find('.brush .overlay').element, 200);
    drag('mousemove', window, 600);
    drag('mouseup', window, 600);
    await vi.waitFor(() => expect(draws).toBeGreaterThan(0));
    await w.vm.$nextTick();

    expect(draws).toBe(1);
    observer.disconnect();
  });

  it('tells the user when the PNG cannot be created', async () => {
    const w = await mountPlot();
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
