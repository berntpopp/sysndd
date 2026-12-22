import { describe, it, expect } from 'vitest';
import {
  sortPhenotypeClusterRows,
  filterPhenotypeClusterRows,
  buildPhenotypeClusterExportFilename,
  phenotypeClusterExportSheetName,
  normalizePhenotypeClusterRows,
  PHENOTYPE_CLUSTER_EXPORT_HEADERS,
  type PhenotypeClusterFilter,
  phenotypeClusterVariableLabel,
  buildPhenotypeClusterExportRows,
  formatVTest,
} from './phenotypeClusterTable';

const emptyFilter = (): PhenotypeClusterFilter => ({
  any: { content: null, join_char: null, operator: 'contains' },
  variable: { content: null, join_char: null, operator: 'contains' },
  'p.value': { content: null, join_char: null, operator: 'contains' },
  'v.test': { content: null, join_char: null, operator: 'contains' },
});

describe('sortPhenotypeClusterRows', () => {
  it('returns a copy when no sort column is given', () => {
    const rows = [{ a: 1 }, { a: 2 }];
    const out = sortPhenotypeClusterRows(rows, null, false);
    expect(out).toEqual(rows);
    expect(out).not.toBe(rows);
  });

  it('sorts numeric strings including scientific notation ascending', () => {
    const rows = [{ 'p.value': '1e-3' }, { 'p.value': '1e-20' }, { 'p.value': '5e-5' }];
    const out = sortPhenotypeClusterRows(rows, 'p.value', false);
    expect(out.map((r) => r['p.value'])).toEqual(['1e-20', '5e-5', '1e-3']);
  });

  it('reverses order when descending', () => {
    const rows = [{ v: 1 }, { v: 3 }, { v: 2 }];
    const out = sortPhenotypeClusterRows(rows, 'v', true);
    expect(out.map((r) => r.v)).toEqual([3, 2, 1]);
  });

  it('pushes null/undefined values to the end', () => {
    const rows = [{ v: null }, { v: 2 }, { v: 1 }];
    const out = sortPhenotypeClusterRows(rows, 'v', false);
    expect(out.map((r) => r.v)).toEqual([1, 2, null]);
  });

  it('sorts non-numeric values as lower-cased strings', () => {
    const rows = [{ variable: 'Banana' }, { variable: 'apple' }];
    const out = sortPhenotypeClusterRows(rows, 'variable', false);
    expect(out.map((r) => r.variable)).toEqual(['apple', 'Banana']);
  });

  it('does not mutate the input', () => {
    const rows = [{ v: 2 }, { v: 1 }];
    sortPhenotypeClusterRows(rows, 'v', false);
    expect(rows.map((r) => r.v)).toEqual([2, 1]);
  });
});

describe('filterPhenotypeClusterRows', () => {
  const rows = [
    { variable: 'HP:0001', 'p.value': '0.01', 'v.test': '3.2' },
    { variable: 'HP:0002', 'p.value': '0.50', 'v.test': '0.1' },
  ];

  it('returns all rows when no filter is set', () => {
    expect(filterPhenotypeClusterRows(rows, emptyFilter())).toHaveLength(2);
  });

  it('applies the global "any" filter against all values (case-insensitive)', () => {
    const filter = emptyFilter();
    filter.any.content = 'hp:0001';
    const out = filterPhenotypeClusterRows(rows, filter);
    expect(out).toHaveLength(1);
    expect(out[0].variable).toBe('HP:0001');
  });

  it('applies per-column contains filters', () => {
    const filter = emptyFilter();
    filter['p.value'].content = '0.5';
    const out = filterPhenotypeClusterRows(rows, filter);
    expect(out).toHaveLength(1);
    expect(out[0].variable).toBe('HP:0002');
  });

  it('combines the any filter and column filters (AND)', () => {
    const filter = emptyFilter();
    filter.any.content = 'HP';
    filter['v.test'].content = '3.2';
    const out = filterPhenotypeClusterRows(rows, filter);
    expect(out).toHaveLength(1);
    expect(out[0].variable).toBe('HP:0001');
  });
});

describe('export config', () => {
  it('builds a contextual filename', () => {
    expect(buildPhenotypeClusterExportFilename(3, 'quali_inp_var')).toBe(
      'sysndd_phenotype_cluster_3_quali_inp_var'
    );
  });

  it('maps sheet names per table type', () => {
    expect(phenotypeClusterExportSheetName('quali_inp_var')).toBe('Qualitative Input Variables');
    expect(phenotypeClusterExportSheetName('quanti_sup_var')).toBe(
      'Quantitative Supplementary Variables'
    );
  });

  it('exposes the export headers', () => {
    expect(PHENOTYPE_CLUSTER_EXPORT_HEADERS['p.value']).toBe('p-value');
    expect(PHENOTYPE_CLUSTER_EXPORT_HEADERS.Mean_in_category).toBe('Mean in Category');
  });
});

describe('normalizePhenotypeClusterRows', () => {
  // Regression: BTable renders a blank cell for a dotted field key, so the
  // p-value / v-test columns were empty. The de-dotted aliases fix the display.
  it('adds flat p_value / v_test aliases for the dotted stat keys', () => {
    const out = normalizePhenotypeClusterRows([
      { variable: 'Age of death', 'p.value': 1.7047e-86, 'v.test': 19.7119 },
    ]);
    expect(out[0].p_value).toBe(1.7047e-86);
    expect(out[0].v_test).toBe(19.7119);
  });

  it('preserves the original dotted keys (Excel export still works)', () => {
    const out = normalizePhenotypeClusterRows([{ 'p.value': 0.01, 'v.test': 3.2 }]);
    expect(out[0]['p.value']).toBe(0.01);
    expect(out[0]['v.test']).toBe(3.2);
  });

  it('does not mutate the input rows and tolerates null/undefined', () => {
    const input = [{ variable: 'x', 'p.value': 0.5, 'v.test': 1 }];
    const out = normalizePhenotypeClusterRows(input);
    expect(input[0]).not.toHaveProperty('p_value');
    expect(out).not.toBe(input);
    expect(normalizePhenotypeClusterRows(null)).toEqual([]);
    expect(normalizePhenotypeClusterRows(undefined)).toEqual([]);
  });

  it('carries missing stats through as undefined aliases', () => {
    const out = normalizePhenotypeClusterRows([{ variable: 'only' }]);
    expect(out[0].p_value).toBeUndefined();
    expect(out[0].v_test).toBeUndefined();
  });
});

describe('phenotypeClusterVariableLabel (#630)', () => {
  it('renders the registry-derived supplementary variables readably', () => {
    expect(phenotypeClusterVariableLabel('extraneurological_system_count')).toBe(
      'Extra-neurological organ systems'
    );
    expect(phenotypeClusterVariableLabel('phenotype_id_count')).toBe(
      'Intellectual disability terms'
    );
    expect(phenotypeClusterVariableLabel('gene_entity_count')).toBe(
      'Disease entities per gene'
    );
  });

  it('leaves a qualitative HPO variable untouched', () => {
    expect(phenotypeClusterVariableLabel('Progressive_present')).toBe('Progressive_present');
  });

  it('is defensive about null/undefined', () => {
    expect(phenotypeClusterVariableLabel(null)).toBe('');
    expect(phenotypeClusterVariableLabel(undefined)).toBe('');
  });
});

describe('normalizePhenotypeClusterRows adds the display alias (#630)', () => {
  it('carries variable_label alongside the raw variable', () => {
    const rows = normalizePhenotypeClusterRows([
      { variable: 'extraneurological_system_count', 'p.value': 0.01, 'v.test': 2.4 },
    ]);
    expect(rows[0].variable).toBe('extraneurological_system_count');
    expect(rows[0].variable_label).toBe('Extra-neurological organ systems');
  });
});

describe('buildPhenotypeClusterExportRows (#630)', () => {
  it('writes the readable label into the single variable column', () => {
    const rows = normalizePhenotypeClusterRows([
      { variable: 'extraneurological_system_count', 'p.value': 0.01, 'v.test': 2.4 },
    ]);
    const out = buildPhenotypeClusterExportRows(rows);
    expect(out[0].variable).toBe('Extra-neurological organ systems');
  });

  it('emits no duplicate stat columns', () => {
    const rows = normalizePhenotypeClusterRows([
      { variable: 'Seizures_present', 'p.value': 0.01, 'v.test': 2.4 },
    ]);
    const keys = Object.keys(buildPhenotypeClusterExportRows(rows)[0]);
    expect(keys).not.toContain('variable_label');
    expect(keys).not.toContain('p_value');
    expect(keys).not.toContain('v_test');
    expect(keys.filter((k) => k === 'p.value')).toHaveLength(1);
  });

  it('carries additional stat columns through unchanged', () => {
    const out = buildPhenotypeClusterExportRows([
      { variable: 'x', 'p.value': 1, 'v.test': 2, Mean_in_category: 3.5 },
    ]);
    expect(out[0].Mean_in_category).toBe(3.5);
  });
});

describe('formatVTest', () => {
  it('shortens full-precision values and keeps the sign', () => {
    expect(formatVTest(12.345678901234)).toBe('12.35');
    expect(formatVTest(-3.1)).toBe('-3.10');
  });
  it('shows a dash for missing values', () => {
    expect(formatVTest(null)).toBe('—');
    expect(formatVTest(undefined)).toBe('—');
  });
});
