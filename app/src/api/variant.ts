// app/src/api/variant.ts
//
// Variant resource helpers.
//
// Mirrors api/endpoints/variant_endpoints.R (mounted at /api/variant).
// Phase E.E2: filled during v11.1 Wave 1a (W3).
//
// Used by W5 (`AnalysesVariantCounts.vue`, `AnalysesVariantCorrelogram.vue`)
// and any future variant browse view.

import type { AxiosRequestConfig } from 'axios';
import { apiClient } from './client';

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

export interface VariantCorrelationParams {
  filter?: string;
  /** Server caps at 500. */
  limit?: number;
  offset?: number;
}

/**
 * One cell of the variant correlation matrix. The endpoint melts the
 * presence/absence matrix to long form (`x` × `y` → `value`).
 */
export interface VariantCorrelationCell {
  x: string;
  x_vario_id: string;
  y: string;
  y_vario_id: string;
  value: number;
}

export interface VariantCountParams {
  filter?: string;
  /** Server caps at 500. */
  limit?: number;
  offset?: number;
}

/**
 * One row of the variant-count tally. `count` is `n` from the R handler's
 * `dplyr::tally()`.
 */
export interface VariantCountRow {
  vario_id: string;
  variant_name: string;
  count: number;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/**
 * GET /api/variant/correlation
 * Mirrors api/endpoints/variant_endpoints.R:96 (handler `@get correlation`).
 *
 * Returns the long-form correlation matrix between variants annotated on
 * entities matching `filter`. The R handler defaults `filter` to
 * `"contains(ndd_phenotype_word,Yes),any(category,Definitive)"` when
 * omitted.
 *
 * Throws AxiosError on non-2xx.
 */
export async function getVariantCorrelation(
  params: VariantCorrelationParams = {},
  config?: AxiosRequestConfig
): Promise<VariantCorrelationCell[]> {
  return apiClient.get<VariantCorrelationCell[]>('/api/variant/correlation', {
    ...config,
    params: { ...(config?.params as object | undefined), ...params },
  });
}

/**
 * GET /api/variant/count
 * Mirrors api/endpoints/variant_endpoints.R:192 (handler `@get count`).
 *
 * Returns the count of each variant (vario_id) across entities matching
 * `filter`, sorted by count descending. The R handler defaults `filter` to
 * `"contains(ndd_phenotype_word,Yes),any(category,Definitive)"` when
 * omitted.
 *
 * Throws AxiosError on non-2xx.
 */
export async function getVariantCounts(
  params: VariantCountParams = {},
  config?: AxiosRequestConfig
): Promise<VariantCountRow[]> {
  return apiClient.get<VariantCountRow[]>('/api/variant/count', {
    ...config,
    params: { ...(config?.params as object | undefined), ...params },
  });
}
