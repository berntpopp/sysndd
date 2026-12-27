import { flushPromises, mount } from '@vue/test-utils';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { ref } from 'vue';
import { ACMG_COLORS } from '@/types/alphafold';
import type { ClinVarVariant } from '@/types/external';

const viewer = vi.hoisted(() => ({
  loadStructure: vi.fn(),
  addVariantMarker: vi.fn(),
  removeVariantMarker: vi.fn(),
  isInitialized: null as unknown as { value: boolean },
}));

vi.mock('@/composables/use3DStructure', () => ({
  use3DStructure: () => {
    viewer.isInitialized = ref(false);
    return {
      ...viewer,
      isLoading: ref(false),
      error: ref(null),
      activeRepresentation: ref('cartoon'),
      isBuilding: ref(false),
      clearAllVariantMarkers: vi.fn(),
      setRepresentation: vi.fn(),
      resetView: vi.fn(),
      exportPNG: vi.fn(),
    };
  },
}));

import ProteinStructure3D from './ProteinStructure3D.vue';

const variant = (
  variant_id: string,
  hgvsp: string,
  clinical_significance: string
): ClinVarVariant => ({
  variant_id,
  hgvsp,
  clinical_significance,
  clinvar_variation_id: '1',
  gold_stars: 1,
  hgvsc: null,
  in_gnomad: false,
  major_consequence: 'missense_variant',
  pos: 1,
  review_status: '',
});

async function mountViewer() {
  const wrapper = mount(ProteinStructure3D, {
    props: {
      geneSymbol: 'MECP2',
      structureUrl: '/AF-P51608-F1.pdb',
      variants: [
        variant('X-1-C-T', 'p.Arg10His', 'Pathogenic'),
        variant('X-2-G-A', 'p.Arg10Cys', 'Benign'),
      ],
    },
    global: {
      stubs: {
        BSpinner: { template: '<i />' },
        BButton: { template: '<button><slot /></button>' },
        BButtonGroup: { template: '<div><slot /></div>' },
      },
    },
  });
  viewer.isInitialized.value = true;
  await flushPromises();
  return wrapper;
}

describe('ProteinStructure3D', () => {
  beforeEach(() => {
    vi.clearAllMocks();
    viewer.loadStructure.mockResolvedValue(undefined);
  });

  it('keeps the marker of a residue while another ticked variant sits on it', async () => {
    const wrapper = await mountViewer();
    const box = (hgvsp: string) =>
      wrapper.get(`input[aria-label="Highlight ${hgvsp} on 3D structure"]`);
    await box('p.Arg10His').trigger('change');
    await box('p.Arg10Cys').trigger('change');
    expect(viewer.addVariantMarker.mock.calls).toEqual([
      [10, ACMG_COLORS.pathogenic, 'p.Arg10His'],
    ]);

    await box('p.Arg10His').trigger('change');
    expect(viewer.removeVariantMarker).not.toHaveBeenCalled();
    expect(viewer.addVariantMarker).toHaveBeenLastCalledWith(10, ACMG_COLORS.benign, 'p.Arg10Cys');

    await box('p.Arg10Cys').trigger('change');
    expect(viewer.removeVariantMarker.mock.calls).toEqual([[10]]);
  });

  it('hides the viewer and its toolbar while the error is shown', async () => {
    viewer.loadStructure.mockRejectedValueOnce(new Error('no file'));
    const wrapper = await mountViewer();
    const layout = () => wrapper.get<HTMLElement>('.viewer-layout').element.style.display;
    expect(wrapper.get('[role="alert"]').text()).toContain('Failed to load 3D structure');
    expect(layout()).toBe('none');

    await wrapper.get('[role="alert"] button').trigger('click');
    await flushPromises();
    expect(wrapper.find('[role="alert"]').exists()).toBe(false);
    expect(layout()).toBe('');
  });
});
