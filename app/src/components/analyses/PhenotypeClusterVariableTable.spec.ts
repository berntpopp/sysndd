import { mount } from '@vue/test-utils';
import { describe, expect, it, vi } from 'vitest';
import PhenotypeClusterVariableTable from './PhenotypeClusterVariableTable.vue';
import { normalizePhenotypeClusterRows } from './phenotypeClusterTable';

vi.mock('@/composables/useToast', () => ({ default: () => ({ makeToast: vi.fn() }) }));

describe('PhenotypeClusterVariableTable', () => {
  it('shortens the full-precision statistics the API serves', () => {
    const wrapper = mount(PhenotypeClusterVariableTable, {
      props: {
        selectedCluster: {
          quali_inp_var: normalizePhenotypeClusterRows([
            { variable: 'Seizures_present', 'p.value': 0.0000412345678, 'v.test': 4.10234567891 },
          ]),
        },
        activeCluster: 1,
      },
      global: { directives: { 'b-tooltip': {} } },
    });
    const text = wrapper.text();
    expect(text).toContain('Seizures_present');
    expect(text).toContain('4.12e-5');
    expect(text).toContain('4.10');
    expect(text).not.toContain('4.10234567891');
  });
});
