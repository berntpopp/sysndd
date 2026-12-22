import { describe, expect, it } from 'vitest';
import type { ClinVarVariant } from '@/types/external';
import { ACMG_COLORS } from '@/types/alphafold';
import { buildStructureMarkers, UNCLASSIFIED_MARKER_COLOR } from './structureMarkers';

const variant = (hgvsp: string, clinical_significance: string): ClinVarVariant => ({
  clinical_significance,
  clinvar_variation_id: '1',
  gold_stars: 1,
  hgvsc: null,
  hgvsp,
  in_gnomad: false,
  major_consequence: 'missense_variant',
  pos: 1,
  review_status: '',
  variant_id: hgvsp,
});

describe('buildStructureMarkers', () => {
  const trp = variant('p.Arg10Trp', 'Benign');
  const gln = variant('p.Arg10Gln', 'Pathogenic');

  it('shows the most severe selected variant of a residue, whatever the order', () => {
    for (const selected of [
      [trp, gln],
      [gln, trp],
    ]) {
      expect(buildStructureMarkers(selected, [])).toEqual(
        new Map([[10, { color: ACMG_COLORS.pathogenic, label: 'p.Arg10Gln' }]])
      );
    }
  });

  it('falls back to the remaining variant when the severe class is hidden', () => {
    expect(buildStructureMarkers([trp, gln], ['pathogenic']).get(10)).toEqual({
      color: ACMG_COLORS.benign,
      label: 'p.Arg10Trp',
    });
    expect(buildStructureMarkers([gln], ['pathogenic']).size).toBe(0);
  });

  it('greys unclassified terms and skips variants without a residue', () => {
    const drug = variant('p.Gly5Ser', 'drug response');
    const stop = variant('p.Arg7Ter', 'Pathogenic');
    expect(buildStructureMarkers([drug, stop], [])).toEqual(
      new Map([[5, { color: UNCLASSIFIED_MARKER_COLOR, label: 'p.Gly5Ser' }]])
    );
  });
});
