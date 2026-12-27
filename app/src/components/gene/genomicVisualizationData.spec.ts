import { describe, expect, it } from 'vitest';

import type { ClinVarVariant } from '@/types/external';
import type { EnsemblGeneStructure } from '@/types/ensembl';
import { buildGenomicVariants, buildProteinPlotData } from './genomicVisualizationData';

const structure: EnsemblGeneStructure = {
  source: 'ensembl',
  gene_symbol: 'TEST',
  gene_id: 'ENSG00000000001',
  chromosome: '1',
  start: 1000,
  end: 4000,
  strand: 1,
  canonical_transcript: {
    transcript_id: 'ENST00000000001',
    start: 1000,
    end: 4000,
    biotype: 'protein_coding',
    exons: [{ id: 'e1', start: 1000, end: 4000 }],
    cds_start: 1100,
    cds_end: 2000,
  },
};

function variant(overrides: Record<string, unknown>): ClinVarVariant {
  return {
    variant_id: '1-1500-A-G',
    pos: 1500,
    hgvsc: 'c.10A>G',
    hgvsp: 'p.Lys4Glu',
    clinical_significance: 'Pathogenic',
    clinvar_variation_id: 7,
    gold_stars: 2,
    review_status: 'criteria provided',
    major_consequence: 'missense_variant',
    in_gnomad: false,
    ...overrides,
  } as unknown as ClinVarVariant;
}

describe('buildGenomicVariants', () => {
  it('draws every variant at its reported position, whatever its consequence', () => {
    const { variants, unplacedCount } = buildGenomicVariants(
      [
        variant({}),
        // Splice, intronic and UTR variants have no protein name; Plumber sends `{}`.
        variant({ pos: 2101, variant_id: '1-2101-G-A', hgvsc: 'c.88+1G>A', hgvsp: {} }),
        variant({ pos: 3999, variant_id: '1-3999-C-T', hgvsc: 'c.*37C>T', hgvsp: {} }),
      ],
      structure
    );

    expect(variants.map((v) => v.genomicPosition)).toEqual([1500, 2101, 3999]);
    expect(variants.every((v) => v.positionSource === 'reported')).toBe(true);
    expect(variants.map((v) => v.isSpliceVariant)).toEqual([false, true, false]);
    expect(variants[2].proteinHGVS).toBe('N/A');
    expect(unplacedCount).toBe(0);
  });

  it('counts variants it cannot place instead of dropping them silently', () => {
    const { variants, unplacedCount } = buildGenomicVariants(
      [
        variant({ pos: 999 }), // outside the gene
        variant({ pos: null, variant_id: '', hgvsc: {}, hgvsp: {} }),
        variant({ pos: null, variant_id: '', hgvsc: 'c.1A>G' }),
      ],
      structure
    );

    expect(unplacedCount).toBe(2);
    expect(variants).toHaveLength(1);
    expect(variants[0]).toMatchObject({ genomicPosition: 1100, positionSource: 'estimated' });
  });

  it('returns nothing until both inputs are there', () => {
    expect(buildGenomicVariants(null, structure)).toEqual({ variants: [], unplacedCount: 0 });
    expect(buildGenomicVariants([variant({})], null)).toEqual({ variants: [], unplacedCount: 0 });
  });
});

describe('buildProteinPlotData', () => {
  it('is null only when both sources are missing', () => {
    expect(buildProteinPlotData(null, null)).toBeNull();
    expect(buildProteinPlotData(null, [variant({})])?.variants).toHaveLength(1);
    const uniprot = {
      source: 'uniprot',
      gene_symbol: 'TEST',
      accession: 'P1',
      protein_name: 'Test protein',
      protein_length: '300',
      domains: [{ type: 'DOMAIN', begin: '10', end: '20' }],
    };
    expect(buildProteinPlotData(uniprot, null)).toMatchObject({
      proteinLength: 300,
      variants: [],
      domains: [{ type: 'DOMAIN', description: '', begin: 10, end: 20 }],
    });
  });
});
