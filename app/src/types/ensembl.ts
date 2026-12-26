// app/src/types/ensembl.ts

/**
 * TypeScript type definitions for Ensembl gene structure data
 *
 * Defines interfaces for the Ensembl REST API response from the backend proxy
 * (api/functions/external-proxy-ensembl.R) and helper functions for processing
 * gene structure data for D3.js visualization.
 *
 * The backend proxy fetches gene structure information including exons,
 * transcript coordinates, and strand direction. These types bridge the
 * backend response to the frontend rendering pipeline.
 */

/**
 * Individual exon within a transcript
 * Maps from backend `external-proxy-ensembl.R` response exon objects
 */
export interface EnsemblExon {
  /** Ensembl exon ID (e.g., "ENSE00001234567") */
  id: string;
  /** Genomic start coordinate (GRCh38) */
  start: number;
  /** Genomic end coordinate (GRCh38) */
  end: number;
}

/**
 * Transcript information including exons
 * Maps from canonical_transcript in backend response
 */
export interface EnsemblTranscript {
  /** Ensembl transcript ID (e.g., "ENST00000302278") */
  transcript_id: string;
  /** Transcript genomic start coordinate */
  start: number;
  /** Transcript genomic end coordinate */
  end: number;
  /** Transcript biotype (e.g., "protein_coding") */
  biotype: string;
  /** Array of exons in this transcript */
  exons: EnsemblExon[];
  /**
   * Genomic bounds of the coding region, start codon to stop codon (start < end on
   * both strands). Absent for non-coding transcripts.
   */
  cds_start?: number;
  cds_end?: number;
}

/**
 * Complete gene structure response from Ensembl backend proxy
 * Shape matches api/functions/external-proxy-ensembl.R return value
 */
export interface EnsemblGeneStructure {
  /** Data source identifier (always "ensembl") */
  source: string;
  /** Gene symbol (e.g., "BRCA1") */
  gene_symbol: string;
  /** Ensembl gene ID (e.g., "ENSG00000012048") */
  gene_id: string;
  /** Chromosome (e.g., "17") */
  chromosome: string;
  /** Gene genomic start coordinate */
  start: number;
  /** Gene genomic end coordinate */
  end: number;
  /** Strand direction (1 for forward/+, -1 for reverse/-) */
  strand: number;
  /** Canonical transcript (main isoform) with exons */
  canonical_transcript: EnsemblTranscript;
}

/**
 * Exon classification for rendering
 * Distinguishes coding exons from UTR regions; `unknown` when the transcript has
 * no reported coding region.
 */
export type ExonType = 'coding' | '5_utr' | '3_utr' | 'unknown';

/**
 * Processed exon with type classification
 * Ready for visualization rendering
 */
export interface ClassifiedExon {
  /** Ensembl exon ID */
  id: string;
  /** Genomic start coordinate */
  start: number;
  /** Genomic end coordinate */
  end: number;
  /** Exon type (coding vs UTR); an exon is `coding` when any part of it is */
  type: ExonType;
  /** The coding part of the exon, null when it has none (or it is unknown) */
  codingPart: { start: number; end: number } | null;
  /** 1-based exon number in transcript order: exon 1 holds the transcript's 5' end */
  exonNumber: number;
}

/**
 * Intron calculated from gap between consecutive exons
 */
export interface Intron {
  /** Intron start coordinate (previous exon end) */
  start: number;
  /** Intron end coordinate (next exon start) */
  end: number;
}

/**
 * Fully processed gene structure data ready for D3 rendering
 * All coordinates and classifications computed
 */
export interface GeneStructureRenderData {
  /** Gene symbol for display */
  geneSymbol: string;
  /** Transcript ID for reference */
  transcriptId: string;
  /** Chromosome identifier */
  chromosome: string;
  /** Gene start coordinate */
  geneStart: number;
  /** Gene end coordinate */
  geneEnd: number;
  /** Strand direction (converted to +/- string) */
  strand: '+' | '-';
  /** Classified exons with types */
  exons: ClassifiedExon[];
  /** Calculated introns */
  introns: Intron[];
  /** Total number of exons */
  exonCount: number;
  /** Gene length in base pairs */
  geneLength: number;
}

/**
 * Classify exons as coding or UTR and number them
 *
 * @param exons - Array of exons from Ensembl API
 * @param strand - Strand direction (1 for +, -1 for -)
 * @param cdsStart - Lower genomic bound of the coding region, if known
 * @param cdsEnd - Upper genomic bound of the coding region, if known
 * @returns Exons in genomic order (left-to-right, as they are drawn)
 *
 * On the - strand the transcript runs right to left, so the rightmost exon is
 * exon 1 and exons left of the coding region are 3' UTR.
 */
export function classifyExons(
  exons: EnsemblExon[],
  strand: number,
  cdsStart?: number,
  cdsEnd?: number
): ClassifiedExon[] {
  const sortedExons = [...exons].sort((a, b) => a.start - b.start);

  const classify = (exon: EnsemblExon): Pick<ClassifiedExon, 'type' | 'codingPart'> => {
    if (cdsStart === undefined || cdsEnd === undefined) {
      return { type: 'unknown', codingPart: null };
    }
    if (exon.end < cdsStart) return { type: strand === 1 ? '5_utr' : '3_utr', codingPart: null };
    if (exon.start > cdsEnd) return { type: strand === 1 ? '3_utr' : '5_utr', codingPart: null };
    return {
      type: 'coding',
      codingPart: { start: Math.max(exon.start, cdsStart), end: Math.min(exon.end, cdsEnd) },
    };
  };

  return sortedExons.map((exon, index) => ({
    id: exon.id,
    start: exon.start,
    end: exon.end,
    ...classify(exon),
    exonNumber: strand === -1 ? sortedExons.length - index : index + 1,
  }));
}

/**
 * Calculate introns from gaps between consecutive exons
 *
 * @param exons - Array of classified exons (must be sorted by start coordinate)
 * @returns Array of introns (gaps between exons)
 *
 * Assumes exons are sorted in genomic order (ascending start coordinate).
 * For each consecutive pair of exons, creates an intron spanning the gap.
 * Skips gaps <= 0 (which would indicate overlapping exons, an error condition).
 */
export function calculateIntrons(exons: ClassifiedExon[]): Intron[] {
  const introns: Intron[] = [];

  for (let i = 0; i < exons.length - 1; i++) {
    const currentExon = exons[i];
    const nextExon = exons[i + 1];

    // Calculate gap between current exon end and next exon start
    const gap = nextExon.start - currentExon.end;

    // Only create intron if there's a positive gap
    if (gap > 0) {
      introns.push({
        start: currentExon.end,
        end: nextExon.start,
      });
    }
  }

  return introns;
}

/**
 * Format genomic coordinate with abbreviated units
 *
 * @param value - Coordinate value in base pairs
 * @returns Formatted string with Mb, kb, or bp units
 *
 * Examples:
 * - 12,350,000 -> "12.35 Mb"
 * - 45,600 -> "45.6 kb"
 * - 456 -> "456 bp"
 */
export function formatGenomicCoordinate(value: number): string {
  if (value >= 1_000_000) {
    // Megabases (Mb)
    const mb = value / 1_000_000;
    return `${mb.toFixed(2)} Mb`;
  } else if (value >= 1_000) {
    // Kilobases (kb)
    const kb = value / 1_000;
    return `${kb.toFixed(1)} kb`;
  } else {
    // Base pairs (bp)
    return `${value} bp`;
  }
}

/**
 * Process Ensembl gene structure response into render-ready format
 *
 * @param data - Raw Ensembl gene structure from backend proxy
 * @returns Fully processed data ready for D3 visualization
 *
 * Orchestrates the full processing pipeline:
 * 1. Classify exons against the transcript's coding region
 * 2. Calculate introns from exon gaps
 * 3. Convert strand from 1/-1 to '+'/'-' string
 * 4. Compute derived metrics (gene length, exon count)
 * 5. Return structured data for D3 rendering
 */
export function processEnsemblResponse(data: EnsemblGeneStructure): GeneStructureRenderData {
  const { exons, cds_start: cdsStart, cds_end: cdsEnd } = data.canonical_transcript;
  const classifiedExons = classifyExons(exons, data.strand, cdsStart, cdsEnd);

  // Calculate introns
  const introns = calculateIntrons(classifiedExons);

  // Convert strand to string format
  const strand: '+' | '-' = data.strand === 1 ? '+' : '-';

  // Compute gene length
  const geneLength = data.end - data.start + 1;

  return {
    geneSymbol: data.gene_symbol,
    transcriptId: data.canonical_transcript.transcript_id,
    chromosome: data.chromosome,
    geneStart: data.start,
    geneEnd: data.end,
    strand,
    exons: classifiedExons,
    introns,
    exonCount: classifiedExons.length,
    geneLength,
  };
}
