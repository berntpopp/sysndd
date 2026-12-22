/**
 * genomicVisualizationData.ts
 *
 * Pure data-transform helpers for GenomicVisualizationTabs.vue:
 *  - protein lollipop data (UniProt domains + ClinVar variants)
 *  - ClinVar variants at their genomic positions for the gene-structure plot
 *
 * Extracted from GenomicVisualizationTabs.vue so the component stays a thin
 * tab/loading shell. These functions are framework-agnostic and unit-testable.
 */

import type {
  ProteinPlotData,
  ProcessedVariant,
  ProteinDomain,
  PathogenicityClass,
} from '@/types/protein';
import { normalizeClassification, parseProteinPosition } from '@/types/protein';
import type { EnsemblGeneStructure } from '@/types/ensembl';
import type { ClinVarVariant } from '@/types/external';
import { normalizeConditionList } from './proteinLollipopControls';
import { buildTranscriptMap, locateVariant, type PositionSource } from './variantGenomicMapping';

/**
 * UniProt domain feature from the API response
 */
export interface UniProtDomainFeature {
  type: string;
  description?: string;
  begin: number | string;
  end: number | string;
}

/**
 * UniProt API response structure
 */
export interface UniProtData {
  source: string;
  gene_symbol: string;
  accession: string;
  protein_name: string;
  protein_length: number | string;
  domains: UniProtDomainFeature[];
}

/**
 * Genomic variant for gene structure plot
 */
export interface GenomicVariant {
  /** GRCh38 position */
  genomicPosition: number;
  /** `estimated` when derived from the HGVS name instead of reported with the variant */
  positionSource: PositionSource;
  proteinHGVS: string;
  codingHGVS: string;
  classification: PathogenicityClass;
  goldStars: number;
  reviewStatus: string;
  clinvarId: string;
  variantId: string;
  majorConsequence: string;
  isSpliceVariant?: boolean;
  conditions: string[];
  mondoIds: string[];
  omimIds: string[];
}

export interface GenomicVariantSet {
  variants: GenomicVariant[];
  /** Variants without a usable position, or positioned outside the gene */
  unplacedCount: number;
}

/**
 * Build the protein lollipop plot data from UniProt + ClinVar inputs.
 *
 * Returns null when neither usable UniProt nor usable ClinVar data is present.
 */
export function buildProteinPlotData(args: {
  uniprotData: UniProtData | null;
  uniprotError: string | null;
  clinvarVariants: ClinVarVariant[] | null;
  clinvarError: string | null;
}): ProteinPlotData | null {
  const { uniprotData, uniprotError, clinvarVariants, clinvarError } = args;
  const hasUniprot = uniprotData && !uniprotError;
  const hasClinvar = clinvarVariants && !clinvarError;

  if (!hasUniprot && !hasClinvar) return null;

  // Process domains from UniProt response
  const domains: ProteinDomain[] = hasUniprot
    ? (uniprotData?.domains || []).map((d) => ({
        type: d.type,
        description: d.description || '',
        begin: Number(d.begin),
        end: Number(d.end),
      }))
    : [];

  // Process variants from ClinVar response
  const variants: ProcessedVariant[] = hasClinvar
    ? (clinvarVariants || [])
        .map((v) => {
          const parsed = parseProteinPosition(v.hgvsp, v.hgvsc);
          if (!parsed) return null;
          return {
            proteinPosition: parsed.position,
            proteinHGVS: typeof v.hgvsp === 'string' ? v.hgvsp : 'N/A',
            codingHGVS: typeof v.hgvsc === 'string' ? v.hgvsc : 'N/A',
            classification: normalizeClassification(v.clinical_significance),
            goldStars: v.gold_stars,
            reviewStatus: v.review_status,
            clinvarId: String(v.clinvar_variation_id),
            variantId: v.variant_id,
            majorConsequence: v.major_consequence,
            isSpliceVariant: parsed.isSplice,
            inGnomad: v.in_gnomad,
            conditions: normalizeConditionList(v.conditions),
            mondoIds: v.mondo_ids ?? [],
            omimIds: v.omim_ids ?? [],
          } as ProcessedVariant;
        })
        .filter((v): v is ProcessedVariant => v !== null)
    : [];

  // Calculate protein length
  const uniprotLength = hasUniprot ? Number(uniprotData?.protein_length) : 0;
  const maxVariantPosition =
    variants.length > 0 ? Math.max(...variants.map((v) => v.proteinPosition)) : 0;
  const proteinLength = Math.max(uniprotLength, maxVariantPosition);
  const proteinName = hasUniprot ? uniprotData?.protein_name || '' : '';
  const accession = hasUniprot ? uniprotData?.accession || '' : '';

  return {
    proteinLength,
    proteinName,
    accession,
    domains,
    variants,
  };
}

/**
 * Build the variants of the gene-structure plot. Each one keeps its own genomic
 * position, so splice, intronic and UTR variants are drawn where they are.
 */
export function buildGenomicVariants(
  clinvarVariants: ClinVarVariant[] | null,
  structure: EnsemblGeneStructure | null
): GenomicVariantSet {
  if (!clinvarVariants || !structure) return { variants: [], unplacedCount: 0 };

  const transcriptMap = buildTranscriptMap(structure);
  const variants: GenomicVariant[] = [];

  for (const v of clinvarVariants) {
    const location = locateVariant(v, transcriptMap);
    if (!location || location.position < structure.start || location.position > structure.end) {
      continue;
    }

    variants.push({
      genomicPosition: location.position,
      positionSource: location.source,
      proteinHGVS: typeof v.hgvsp === 'string' ? v.hgvsp : 'N/A',
      codingHGVS: typeof v.hgvsc === 'string' ? v.hgvsc : 'N/A',
      classification: normalizeClassification(v.clinical_significance),
      goldStars: v.gold_stars,
      reviewStatus: v.review_status,
      clinvarId: String(v.clinvar_variation_id),
      variantId: v.variant_id,
      majorConsequence: v.major_consequence,
      isSpliceVariant: parseProteinPosition(v.hgvsp, v.hgvsc)?.isSplice ?? false,
      conditions: normalizeConditionList(v.conditions),
      mondoIds: v.mondo_ids ?? [],
      omimIds: v.omim_ids ?? [],
    });
  }

  return { variants, unplacedCount: clinvarVariants.length - variants.length };
}
