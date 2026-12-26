import { describe, expect, it } from 'vitest';
import { processEnsemblResponse, type EnsemblGeneStructure } from './ensembl';

const exons = [
  { id: 'left', start: 101, end: 110 },
  { id: 'middle', start: 301, end: 330 },
  { id: 'right', start: 501, end: 530 },
];

function structure(strand: 1 | -1, cds?: [number, number]): EnsemblGeneStructure {
  return {
    source: 'ensembl',
    gene_symbol: 'TEST',
    gene_id: 'ENSG00000000001',
    chromosome: '1',
    start: 101,
    end: 530,
    strand,
    canonical_transcript: {
      transcript_id: 'ENST00000000001',
      start: 101,
      end: 530,
      biotype: 'protein_coding',
      exons,
      ...(cds ? { cds_start: cds[0], cds_end: cds[1] } : {}),
    },
  };
}

describe('processEnsemblResponse', () => {
  it('numbers exons along the transcript, so exon 1 is on the right on the reverse strand', () => {
    const numbers = (strand: 1 | -1) =>
      processEnsemblResponse(structure(strand)).exons.map((e) => [e.id, e.exonNumber]);

    expect(numbers(1)).toEqual([
      ['left', 1],
      ['middle', 2],
      ['right', 3],
    ]);
    expect(numbers(-1)).toEqual([
      ['left', 3],
      ['middle', 2],
      ['right', 1],
    ]);
  });

  it("tells UTR from coding exons, with 5' and 3' set by the strand", () => {
    const types = (strand: 1 | -1) =>
      processEnsemblResponse(structure(strand, [306, 330])).exons.map((e) => e.type);

    expect(types(1)).toEqual(['5_utr', 'coding', '3_utr']);
    expect(types(-1)).toEqual(['3_utr', 'coding', '5_utr']);
  });

  it('reports the coding part of an exon that is only partly coding', () => {
    const parts = processEnsemblResponse(structure(1, [306, 525])).exons.map((e) => e.codingPart);
    expect(parts).toEqual([null, { start: 306, end: 330 }, { start: 501, end: 525 }]);
  });

  it('does not call exons coding when the transcript reports no coding region', () => {
    const { exons: classified } = processEnsemblResponse(structure(1));
    expect(classified.every((e) => e.type === 'unknown' && e.codingPart === null)).toBe(true);
  });

  it('counts both ends of the gene, as Ensembl coordinates are inclusive', () => {
    expect(processEnsemblResponse(structure(1)).geneLength).toBe(430);
  });
});
