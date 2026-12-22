// app/src/types/alphafold.ts
/**
 * Type definitions for AlphaFold 3D structure data and ACMG clinical variant classification
 *
 * This module provides:
 * - AlphaFoldMetadata interface (matches backend external-proxy-alphafold.R response)
 * - ACMG color constants (shared source of truth for GeneClinVarCard, lollipop plot, 3D viewer)
 * - Helper functions for variant position parsing and significance classification
 */

import { normalizeClinVarSignificance } from './clinvarSignificance';

/**
 * AlphaFold structure prediction metadata
 *
 * Response structure from backend /api/external/alphafold/structure/<symbol> endpoint.
 * Matches external-proxy-alphafold.R return structure.
 */
export interface AlphaFoldMetadata {
  /** Source identifier (always "alphafold") */
  source: string;

  /** HGNC gene symbol */
  gene_symbol: string;

  /** UniProt accession (e.g., "P38398") */
  uniprot_accession: string;

  /** AlphaFold entry identifier (e.g., "AF-P38398-F1") */
  entry_id: string;

  /** URL to PDB format structure file */
  pdb_url: string;

  /** URL to mmCIF format structure file */
  cif_url: string;

  /** URL to BinaryCIF format structure file */
  bcif_url: string;

  /** URL to Predicted Aligned Error (PAE) image */
  pae_image_url: string;

  /** URL for viewer (same as cif_url) */
  model_url: string;

  /** ISO date of model creation */
  model_created_date: string;

  /** Latest model version number */
  latest_version: number;
}

/**
 * ACMG pathogenicity classification colors
 *
 * Shared color palette for all ACMG-colored components:
 * - GeneClinVarCard.vue (badge colors)
 * - Protein domain lollipop plot (variant markers)
 * - 3D structure viewer (variant spheres)
 *
 * Colors match Bootstrap variants and GeneClinVarCard custom badge styles:
 * - pathogenic: Bootstrap danger (#dc3545)
 * - likely_pathogenic: Custom orange (#fd7e14, .badge-lp)
 * - vus: Bootstrap warning (#ffc107)
 * - likely_benign: Custom teal (#20c997, .badge-lb)
 * - benign: Bootstrap success (#28a745)
 */
export const ACMG_COLORS = {
  pathogenic: '#dc3545',
  likely_pathogenic: '#fd7e14',
  vus: '#ffc107',
  likely_benign: '#20c997',
  benign: '#28a745',
  // Submitters disagree — the value of the shared $purple token
  // (app/src/assets/scss/_variables.scss), deliberately outside the ramp.
  conflicting: '#6f42c1',
} as const;

/**
 * ACMG pathogenicity classification text labels
 */
export const ACMG_LABELS = {
  pathogenic: 'Pathogenic',
  likely_pathogenic: 'Likely Pathogenic',
  vus: 'VUS',
  likely_benign: 'Likely Benign',
  benign: 'Benign',
  conflicting: 'Conflicting',
} as const;

/**
 * ACMG pathogenicity classification type
 */
export type AcmgClassification = keyof typeof ACMG_COLORS;

/**
 * AlphaFold pLDDT confidence score legend
 *
 * AlphaFold stores per-residue confidence (pLDDT) in the B-factor column.
 * These colors match the AlphaFold Database convention:
 * - Very High (>90): Dark blue (#0053d6)
 * - Confident (70-90): Light blue (#65cbf3)
 * - Low (50-70): Yellow (#ffdb13)
 * - Very Low (<50): Orange (#ff7d45)
 *
 * The 3D viewer paints its representations with these bands through
 * `composables/plddtColorScheme.ts`.
 */
export const PLDDT_LEGEND = [
  { label: 'Very High (>90)', color: '#0053d6', min: 90, max: 100 },
  { label: 'Confident (70-90)', color: '#65cbf3', min: 70, max: 90 },
  { label: 'Low (50-70)', color: '#ffdb13', min: 50, max: 70 },
  { label: 'Very Low (<50)', color: '#ff7d45', min: 0, max: 50 },
] as const;

/**
 * 3D structure representation types
 *
 * Supported NGL Viewer representation styles:
 * - cartoon: Ribbon diagram (default, shows secondary structure)
 * - surface: Molecular surface (shows protein envelope)
 * - ball+stick: Atomic detail (all atoms as spheres and bonds)
 */
export type RepresentationType = 'cartoon' | 'surface' | 'ball+stick';

/**
 * Check if a variant is mappable to 3D structure
 *
 * Only missense and inframe variants can be meaningfully highlighted on AlphaFold
 * 3D structures. Frameshifts, stops, and splice variants are excluded because:
 * - Frameshifts: Protein is truncated/altered downstream, no meaningful single position
 * - Stop/nonsense: Protein terminates, no residue to highlight
 * - Splice variants: No protein-level position available
 *
 * @param hgvsp - HGVS protein notation string
 * @returns true if variant is missense or inframe (mappable to 3D)
 *
 * @example
 * isStructureMappableVariant("p.Arg123Trp")  // → true (missense)
 * isStructureMappableVariant("p.Gly789del")  // → true (inframe deletion)
 * isStructureMappableVariant("p.Met100_Ala102dup")  // → true (inframe dup)
 * isStructureMappableVariant("p.Gln456*")    // → false (stop)
 * isStructureMappableVariant("p.Glu123fs")   // → false (frameshift)
 * isStructureMappableVariant(null)           // → false
 */
export function isStructureMappableVariant(hgvsp: string | null | undefined): boolean {
  // Guard against null, undefined, or non-string values (API may return objects/arrays)
  if (!hgvsp || typeof hgvsp !== 'string') return false;

  const lower = hgvsp.toLowerCase();

  // Exclude frameshift variants (fs, frameshift)
  if (lower.includes('fs') || lower.includes('frameshift')) return false;

  // Exclude stop/nonsense variants (*, ter, stop)
  if (hgvsp.includes('*') || lower.includes('ter') || lower.includes('stop')) return false;

  // Exclude splice variants (no "p." prefix or contains splice-related terms)
  if (!hgvsp.startsWith('p.') || lower.includes('splice')) return false;

  // Exclude extension variants (ext)
  if (lower.includes('ext')) return false;

  // Accept missense (p.Arg123Trp) and inframe (p.Gly789del, p.Met100_Ala102dup)
  // These have meaningful single residue positions on the 3D structure
  return true;
}

/**
 * Parse residue number from HGVSP notation for 3D structure mapping
 *
 * Extracts amino acid position from HGVS protein notation (p. format).
 * Only returns position for structure-mappable variants (missense, inframe).
 *
 * Handles:
 * - Missense: "p.Arg123Trp" → 123
 * - Inframe deletion: "p.Gly789del" → 789
 * - Inframe duplication: "p.Met100dup" → 100
 *
 * Returns null for:
 * - Null input
 * - Frameshift variants (e.g., "p.Glu123fs")
 * - Stop/nonsense variants (e.g., "p.Gln456*")
 * - Splice variants
 * - Insertions (position ambiguous: "p.Arg123_Lys124insAla")
 * - Unrecognized format
 *
 * @param hgvsp - HGVS protein notation string (e.g., "p.Arg123Trp")
 * @returns Residue number (1-indexed) or null if not mappable to 3D structure
 *
 * @example
 * parseResidueNumber("p.Arg123Trp")  // → 123 (missense)
 * parseResidueNumber("p.Gly789del")  // → 789 (inframe deletion)
 * parseResidueNumber("p.Gln456*")    // → null (stop - not mappable)
 * parseResidueNumber("p.Glu123fs")   // → null (frameshift - not mappable)
 * parseResidueNumber(null)           // → null
 */
export function parseResidueNumber(hgvsp: string | null | undefined): number | null {
  // First check if this variant type is mappable to 3D structure
  // isStructureMappableVariant handles null/undefined/non-string values
  if (!isStructureMappableVariant(hgvsp)) return null;

  // Match pattern: "p." + 3-letter AA code + digits
  // Captures the digits as group 1
  const match = hgvsp!.match(/p\.\w{3}(\d+)/);

  return match ? parseInt(match[1], 10) : null;
}

/**
 * Classify a ClinVar `clinical_significance` string for the 3D viewer.
 *
 * Thin adapter over the shared table-driven vocabulary — see
 * `clinvarSignificance.ts` for why substring matching is forbidden here
 * (issue #607). Recognised non-ACMG terms (`not provided`, `drug response`, ...)
 * and unresolvable terms both return `null`; the caller renders those gray and
 * labels them with the raw string, which is genuinely informative.
 *
 * `Pathogenic/Likely pathogenic` resolves to `pathogenic`, matching the server
 * and the lollipop. This function previously downgraded it to
 * `likely_pathogenic`, which is why the 3D viewer and the lollipop reported
 * different P/LP splits for identical input.
 *
 * @param significance - ClinVar clinical_significance string
 * @returns ACMG classification, or null when the term is not a tier
 *
 * @example
 * classifyClinicalSignificance("Pathogenic")  // → "pathogenic"
 * classifyClinicalSignificance("Likely_pathogenic")  // → "likely_pathogenic"
 * classifyClinicalSignificance("Conflicting classifications of pathogenicity")  // → "conflicting"
 * classifyClinicalSignificance("not provided")  // → null
 */
export function classifyClinicalSignificance(significance: unknown): AcmgClassification | null {
  switch (normalizeClinVarSignificance(significance)) {
    case 'pathogenic':
      return 'pathogenic';
    case 'likely_pathogenic':
      return 'likely_pathogenic';
    case 'vus':
      return 'vus';
    case 'likely_benign':
      return 'likely_benign';
    case 'benign':
      return 'benign';
    case 'conflicting':
      return 'conflicting';
    default:
      return null;
  }
}
