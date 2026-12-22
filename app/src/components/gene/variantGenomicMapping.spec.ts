import { describe, expect, it } from 'vitest';

import type { ClinVarVariant } from '@/types/external';
import type { EnsemblExon, EnsemblGeneStructure } from '@/types/ensembl';
import { buildTranscriptMap, hgvscToGenomic, locateVariant } from './variantGenomicMapping';

function makeStructure(
  strand: 1 | -1,
  exons: EnsemblExon[],
  cds?: [number, number]
): EnsemblGeneStructure {
  return {
    source: 'ensembl',
    gene_symbol: 'TEST',
    gene_id: 'ENSG00000000001',
    chromosome: '1',
    start: 100,
    end: 600,
    strand,
    canonical_transcript: {
      transcript_id: 'ENST00000000001',
      start: 100,
      end: 600,
      biotype: 'protein_coding',
      exons,
      ...(cds ? { cds_start: cds[0], cds_end: cds[1] } : {}),
    },
  };
}

// UTR-only exon of 10 bases, then two exons of 30 bases with 5 UTR bases at each end:
// a coding sequence of 50 bases, c.1 to c.50.
const forward = makeStructure(
  1,
  [
    { id: 'e3', start: 501, end: 530 },
    { id: 'e1', start: 101, end: 110 },
    { id: 'e2', start: 301, end: 330 },
  ],
  [306, 525]
);
// The same layout read right to left.
const reverse = makeStructure(
  -1,
  [
    { id: 'e3', start: 101, end: 130 },
    { id: 'e2', start: 301, end: 330 },
    { id: 'e1', start: 521, end: 530 },
  ],
  [106, 325]
);

describe('hgvscToGenomic', () => {
  it.each([
    ['c.1A>G', 306, 325],
    ['c.25A>G', 330, 301], // last base of the second exon
    ['c.26A>G', 501, 130], // first base of the third exon, across the intron
    ['c.50A>G', 525, 106], // last base of the stop codon
    ['c.-1A>G', 305, 326],
    ['c.-5A>G', 301, 330],
    ['c.-6A>G', 110, 521], // 5' UTR in the exon before
    ['c.*1A>G', 526, 105],
    ['c.*5A>G', 530, 101],
    ['c.25+1G>A', 331, 300], // donor site
    ['c.26-2A>G', 499, 132], // acceptor site
    ['ENST00000000001.4:c.26_27del', 501, 130],
  ])('maps %s on both strands', (hgvsc, onForward, onReverse) => {
    expect(hgvscToGenomic(hgvsc, buildTranscriptMap(forward)!)).toBe(onForward);
    expect(hgvscToGenomic(hgvsc, buildTranscriptMap(reverse)!)).toBe(onReverse);
  });

  it.each(['c.51A>G', 'c.*6A>G', 'c.-16A>G', 'n.12A>G', 'g.300A>G', ''])(
    'does not place %j, which lies outside the transcript or is not a coding name',
    (hgvsc) => {
      expect(hgvscToGenomic(hgvsc, buildTranscriptMap(forward)!)).toBeNull();
    }
  );
});

describe('buildTranscriptMap', () => {
  it('is null without a coding region, since coding names count from the start codon', () => {
    expect(buildTranscriptMap(makeStructure(1, forward.canonical_transcript.exons))).toBeNull();
    expect(buildTranscriptMap(makeStructure(1, [], [306, 525]))).toBeNull();
  });
});

describe('locateVariant', () => {
  const variant = (overrides: Record<string, unknown>): ClinVarVariant =>
    ({ variant_id: '', pos: undefined, hgvsc: {}, hgvsp: {}, ...overrides }) as never;

  it('uses the reported position even when the name points elsewhere', () => {
    expect(
      locateVariant(variant({ pos: 412, hgvsc: 'c.1A>G' }), buildTranscriptMap(forward))
    ).toEqual({ position: 412, source: 'reported' });
  });

  it('reads the position from the variant id when `pos` is missing', () => {
    expect(locateVariant(variant({ variant_id: 'X-412-A-G' }), null)).toEqual({
      position: 412,
      source: 'reported',
    });
  });

  it('marks positions derived from a name as estimated', () => {
    const map = buildTranscriptMap(reverse);
    expect(locateVariant(variant({ hgvsc: 'c.26A>G' }), map)).toEqual({
      position: 130,
      source: 'estimated',
    });
    // Residue 9 starts at c.25
    expect(locateVariant(variant({ hgvsp: 'p.Lys9Glu' }), map)).toEqual({
      position: 301,
      source: 'estimated',
    });
  });

  it('gives up without a position, a usable name or a coding region', () => {
    expect(locateVariant(variant({}), buildTranscriptMap(forward))).toBeNull();
    expect(locateVariant(variant({ hgvsc: 'c.26A>G' }), null)).toBeNull();
  });
});
