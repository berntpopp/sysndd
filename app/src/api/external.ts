// app/src/api/external.ts
/**
 * External-proxy resource helpers.
 *
 * Phase E.E1 established this module as a stub; Phase E.E3 fills in the
 * first real helper (`getUniprotDomains`) as part of migrating
 * `GeneView.vue` off raw `axios.get`. v11.1 W7 finish-hardening adds the
 * Ensembl gene-structure helper. The gene page reads all of them through the
 * per-source `useGene*` composables, which map "not found" to null.
 *
 * Wire shapes mirror `api/endpoints/external_endpoints.R`. The
 * external-proxy endpoints use `@serializer unboxedJSON`, so responses
 * arrive as plain objects (not the R/Plumber 1-element-array scalar
 * wrapping used by tibble collectors elsewhere). Consumers therefore do
 * NOT need `unwrapScalar`.
 */

import type { AxiosRequestConfig } from 'axios';
import { apiClient } from './client';
import type { AlphaFoldMetadata } from '@/types/alphafold';
import type { EnsemblGeneStructure } from '@/types/ensembl';
import type { ClinVarVariant, MGIPhenotypeData, RGDPhenotypeData } from '@/types/external';

// Re-export so consumers can import the wire-shape type from the same
// surface as the helper (W7 finish-hardening: kills the doubled
// `as unknown as EnsemblGeneStructure` cast that earlier consumers used
// when this module did not yet expose the type).
export type { EnsemblGeneStructure } from '@/types/ensembl';

// ---------------------------------------------------------------------------
// UniProt domain architecture
// ---------------------------------------------------------------------------

/**
 * A single protein feature emitted by UniProt (domain, region, signal, etc.).
 * Mirrors the shape used by `GeneView.vue` — `begin`/`end` can come back as
 * strings for some UniProt entries, so the type accepts both forms.
 */
export interface UniProtDomainFeature {
  type: string;
  description?: string;
  begin: number | string;
  end: number | string;
}

/**
 * Response body from `GET /api/external/uniprot/domains/<symbol>`.
 * The upstream endpoint memoises for 14 days; 404 is the canonical
 * "gene not in UniProt" branch, and consumers typically surface it as
 * "no data" rather than an error.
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
 * GET /api/external/uniprot/domains/<symbol>
 *
 * Returns the protein-domain architecture for the given gene symbol.
 * Throws the underlying `AxiosError` on non-2xx (including the 404
 * "gene not found in UniProt" branch) — callers that want to map 404
 * to "no data, no error" should catch and inspect via `isApiError` +
 * `err.response?.status`. See `GeneView.vue`'s `fetchUniprotData` for
 * the canonical handling pattern.
 */
export async function getUniprotDomains(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<UniProtData> {
  const path = `/api/external/uniprot/domains/${encodeURIComponent(symbol)}`;
  return apiClient.get<UniProtData>(path, config);
}

// ---------------------------------------------------------------------------
// Ensembl gene structure
// ---------------------------------------------------------------------------

/**
 * GET /api/external/ensembl/structure/<symbol>
 * Mirrors `api/endpoints/external_endpoints.R` (`@get ensembl/structure/<symbol>`).
 *
 * Returns gene coordinates, the canonical transcript, and exon array from
 * Ensembl REST (proxied through the SysNDD API, which memoises for 14 days).
 *
 * The R endpoint emits the wire shape with `@serializer unboxedJSON`, so the
 * response arrives as a plain object that aligns structurally with
 * `EnsemblGeneStructure` in `@/types/ensembl`. Throws the underlying
 * `AxiosError` on non-2xx; callers that want to surface "gene not in Ensembl"
 * as an empty state (rather than an error) should catch and inspect
 * `err.response?.status === 404` (mirrors the UniProt helper convention).
 */
export async function getEnsemblStructure(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<EnsemblGeneStructure> {
  const path = `/api/external/ensembl/structure/${encodeURIComponent(symbol)}`;
  return apiClient.get<EnsemblGeneStructure>(path, config);
}

// ---------------------------------------------------------------------------
// gnomAD: ClinVar variants
// ---------------------------------------------------------------------------

/** Response body from `GET /api/external/gnomad/variants/<symbol>`. */
export interface GnomadClinvarVariants {
  source: string;
  gene_symbol: string;
  gene_id: string | null;
  variants: ClinVarVariant[];
  variant_count: number;
}

export interface ClinVarClassificationCounts {
  pathogenic: number;
  likely_pathogenic: number;
  /**
   * Optional on purpose: a deployed API predating #607, or a cached response,
   * simply omits it. Consumers zero-fill; they must never render `undefined`.
   */
  conflicting?: number;
  vus: number;
  likely_benign: number;
  benign: number;
}

export interface ClinVarConsequenceCount {
  key: string;
  label: string;
  count: number;
}

export interface ClinVarClassBreakdown {
  label: string;
  short_label: string;
  count: number;
  consequences: ClinVarConsequenceCount[];
}

export interface ClinVarQualityCounts {
  in_gnomad: number;
  review_stars: Record<string, number>;
}

/** Response body from `GET /api/external/gnomad/variants/<symbol>?summary=true`. */
export interface ClinVarSummary {
  source: string;
  gene_symbol: string;
  gene_id: string | null;
  counts: ClinVarClassificationCounts;
  consequence_counts?: ClinVarConsequenceCount[];
  class_breakdowns?: Partial<Record<keyof ClinVarClassificationCounts, ClinVarClassBreakdown>>;
  quality_counts?: ClinVarQualityCounts;
  other_classifications?: Record<string, number>;
  variant_count: number;
  summary: true;
}

/**
 * GET /api/external/gnomad/variants/<symbol>
 *
 * Returns every ClinVar variant of the gene (about 500 KB for a large gene).
 * Use `getGnomadClinvarSummary` when only counts are needed.
 */
export async function getGnomadClinvarVariants(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<GnomadClinvarVariants> {
  const path = `/api/external/gnomad/variants/${encodeURIComponent(symbol)}`;
  return apiClient.get<GnomadClinvarVariants>(path, config);
}

/**
 * GET /api/external/gnomad/variants/<symbol>?summary=true
 *
 * Returns counts per classification and consequence (under 1 KB).
 */
export async function getGnomadClinvarSummary(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<ClinVarSummary> {
  const path = `/api/external/gnomad/variants/${encodeURIComponent(symbol)}`;
  return apiClient.get<ClinVarSummary>(path, {
    ...config,
    params: { ...config?.params, summary: 'true' },
  });
}

// ---------------------------------------------------------------------------
// AlphaFold
// ---------------------------------------------------------------------------

/**
 * GET /api/external/alphafold/structure/<symbol>
 *
 * Returns the metadata and file URLs of the predicted structure.
 */
export async function getAlphafoldStructure(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<AlphaFoldMetadata> {
  const path = `/api/external/alphafold/structure/${encodeURIComponent(symbol)}`;
  return apiClient.get<AlphaFoldMetadata>(path, config);
}

// ---------------------------------------------------------------------------
// Model organisms
// ---------------------------------------------------------------------------

/** GET /api/external/mgi/phenotypes/<symbol> (mouse) */
export async function getMgiPhenotypes(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<MGIPhenotypeData> {
  const path = `/api/external/mgi/phenotypes/${encodeURIComponent(symbol)}`;
  return apiClient.get<MGIPhenotypeData>(path, config);
}

/** GET /api/external/rgd/phenotypes/<symbol> (rat) */
export async function getRgdPhenotypes(
  symbol: string,
  config?: AxiosRequestConfig
): Promise<RGDPhenotypeData> {
  const path = `/api/external/rgd/phenotypes/${encodeURIComponent(symbol)}`;
  return apiClient.get<RGDPhenotypeData>(path, config);
}
