import { mount } from '@vue/test-utils';
import { describe, expect, it } from 'vitest';
import VariantPanel from './VariantPanel.vue';
import type { ClinVarVariant } from '@/types/external';

const variant: ClinVarVariant = {
  clinical_significance: 'Pathogenic',
  clinvar_variation_id: '123',
  gold_stars: 2,
  hgvsc: 'c.29G>A',
  hgvsp: 'p.Arg10His',
  in_gnomad: false,
  major_consequence: 'missense_variant',
  pos: 1000,
  review_status: 'criteria provided',
  variant_id: '1-1000-G-A',
};

describe('VariantPanel', () => {
  it('renders ClinVar variants as native list items with labelled checkboxes', () => {
    const wrapper = mount(VariantPanel, {
      props: { variants: [variant] },
      global: {
        stubs: {
          BButton: { template: '<button><slot /></button>' },
          VariantTooltip: { template: '<div />' },
        },
      },
    });

    expect(wrapper.get('ul[aria-label="ClinVar variants with protein positions"]')).toBeTruthy();
    expect(wrapper.findAll('ul > li')).toHaveLength(1);
    expect(wrapper.get('li label input').attributes('aria-label')).toContain('p.Arg10His');
  });

  it('keeps two variants at the same residue apart', async () => {
    const other: ClinVarVariant = {
      ...variant,
      hgvsp: 'p.Arg10Cys',
      variant_id: '1-999-C-T',
      clinical_significance: 'Benign',
    };
    const wrapper = mount(VariantPanel, {
      props: { variants: [variant, other] },
      global: { stubs: { BButton: { template: '<button><slot /></button>' } } },
    });
    const boxes = wrapper.findAll<HTMLInputElement>('li input');

    await boxes[0].trigger('change');
    expect(boxes.map((box) => box.element.checked)).toEqual([true, false]);

    await boxes[1].trigger('change');
    expect(boxes.map((box) => box.element.checked)).toEqual([true, true]);
    expect(
      wrapper
        .emitted('toggle-variant')!
        .map(([payload]) => payload as { variant: ClinVarVariant; selected: boolean })
        .map(({ variant: v, selected }) => [v.hgvsp, selected])
    ).toEqual([
      ['p.Arg10His', true],
      ['p.Arg10Cys', true],
    ]);
  });

  it('shows the hover tooltip without re-rendering the list', async () => {
    let updates = 0;
    const wrapper = mount(
      { ...VariantPanel, updated: () => updates++ },
      {
        props: { variants: [variant] },
        global: { stubs: { BButton: { template: '<button><slot /></button>' } } },
      }
    );

    await wrapper.get('li').trigger('mouseenter');
    expect(document.querySelector('.variant-tooltip')?.textContent).toContain('p.Arg10His');
    await wrapper.get('li').trigger('mouseleave');
    expect(document.querySelector('.variant-tooltip')).toBeNull();
    expect(updates).toBe(0);
    wrapper.unmount();
  });
});
