/**
 * variantGenomicMapping.ts
 *
 * Places ClinVar variants on the genome (GRCh38) for the gene-structure plot.
 *
 * The payload carries the genomic position of every variant, so that is what we
 * use. Only when it is missing do we derive a position from the HGVS name and the
 * coding region of the canonical transcript; such positions are marked
 * `estimated`, because ClinVar may have named the variant on another transcript.
 */

import type { ClinVarVariant } from '@/types/external';
import type { EnsemblGeneStructure } from '@/types/ensembl';
import { parseProteinPosition } from '@/types/protein';

export type PositionSource = 'reported' | 'estimated';

export interface VariantLocation {
  position: number;
  source: PositionSource;
}

/** One exon in transcript order; `offset` is the number of transcript bases before it. */
interface TranscriptExon {
  start: number;
  end: number;
  offset: number;
}

/** Everything needed to convert transcript coordinates to genomic ones. */
export interface TranscriptMap {
  exons: TranscriptExon[];
  /** Direction of transcription on the genome: 1 (forward) or -1 (reverse) */
  strand: 1 | -1;
  /** 0-based transcript index of c.1, and of the last base of the stop codon */
  cdsFirst: number;
  cdsLast: number;
}

/** 0-based transcript index of a genomic base, or null when it is not exonic. */
function genomicToTranscript(
  position: number,
  exons: TranscriptExon[],
  strand: 1 | -1
): number | null {
  const exon = exons.find((e) => position >= e.start && position <= e.end);
  if (!exon) return null;
  return exon.offset + (strand === 1 ? position - exon.start : exon.end - position);
}

function transcriptToGenomic(index: number, { exons, strand }: TranscriptMap): number | null {
  const exon = exons.find((e) => index >= e.offset && index <= e.offset + (e.end - e.start));
  if (!exon) return null;
  const within = index - exon.offset;
  return strand === 1 ? exon.start + within : exon.end - within;
}

/**
 * Build the transcript map, or null when the transcript has no coding region: HGVS
 * coding positions count from its start codon, so nothing can be derived without it.
 */
export function buildTranscriptMap(structure: EnsemblGeneStructure): TranscriptMap | null {
  const { exons, cds_start: cdsStart, cds_end: cdsEnd } = structure.canonical_transcript;
  if (!exons?.length || typeof cdsStart !== 'number' || typeof cdsEnd !== 'number') return null;

  const strand = structure.strand === -1 ? -1 : 1;
  let offset = 0;
  const ordered = [...exons]
    .sort((a, b) => strand * (a.start - b.start))
    .map(({ start, end }) => {
      const exon = { start, end, offset };
      offset += end - start + 1; // Ensembl coordinates are inclusive
      return exon;
    });

  const cdsFirst = genomicToTranscript(strand === 1 ? cdsStart : cdsEnd, ordered, strand);
  const cdsLast = genomicToTranscript(strand === 1 ? cdsEnd : cdsStart, ordered, strand);
  if (cdsFirst === null || cdsLast === null) return null;
  return { exons: ordered, strand, cdsFirst, cdsLast };
}

/**
 * Genomic position of the first base named in a coding HGVS string.
 * Handles exonic (c.76), 5'/3' UTR (c.-14, c.*37) and intronic (c.88+1, c.89-2) names.
 */
export function hgvscToGenomic(hgvsc: string, map: TranscriptMap): number | null {
  const match = hgvsc.match(/c\.([-*]?)(\d+)([+-]\d+)?/);
  if (!match) return null;

  const base = parseInt(match[2], 10);
  if (base === 0) return null;
  const index =
    match[1] === '-'
      ? map.cdsFirst - base
      : match[1] === '*'
        ? map.cdsLast + base
        : map.cdsFirst + base - 1;
  if (match[1] === '' && index > map.cdsLast) return null;

  const position = transcriptToGenomic(index, map);
  return position === null ? null : position + map.strand * parseInt(match[3] ?? '0', 10);
}

/** GRCh38 position supplied with the variant: `pos`, else the one in `chrom-pos-ref-alt`. */
function reportedPosition(variant: ClinVarVariant): number | null {
  const candidates = [variant.pos, String(variant.variant_id ?? '').split('-')[1]];
  for (const candidate of candidates) {
    const position = Number(candidate);
    if (Number.isInteger(position) && position > 0) return position;
  }
  return null;
}

/** Locate a variant, or return null when neither route gives a position. */
export function locateVariant(
  variant: ClinVarVariant,
  map: TranscriptMap | null
): VariantLocation | null {
  const reported = reportedPosition(variant);
  if (reported !== null) return { position: reported, source: 'reported' };
  if (!map) return null;

  let position = typeof variant.hgvsc === 'string' ? hgvscToGenomic(variant.hgvsc, map) : null;
  if (position === null) {
    const residue = parseProteinPosition(variant.hgvsp, null);
    if (residue) position = hgvscToGenomic(`c.${residue.position * 3 - 2}`, map);
  }
  return position === null ? null : { position, source: 'estimated' };
}
