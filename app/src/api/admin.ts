// app/src/api/admin.ts
//
// Administrator-only resource helpers.
//
// Mirrors api/endpoints/admin_endpoints.R (mounted at /api/admin).
// Phase E.E2: filled during v11.1 Wave 1a (W3).
//
// Most endpoints are gated by `require_role(req, res, "Administrator")`. The
// typed client does not model auth — `apiClient` injects the bearer token via
// the request interceptor. Callers see 401/403 as `AxiosError` and route them
// through `useAuth.handle401()` (W2).
//
// Async endpoints (`update_ontology_async`, `force_apply_ontology`,
// `publications/refresh`) accept the request and return `{ job_id, status,
// message? }` — callers poll `GET /api/jobs/<job_id>/status` (see `jobs.ts`)
// to consume the result.

import type { AxiosRequestConfig } from 'axios';
import { apiClient } from './client';

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

/**
 * Common envelope returned by async-job submission endpoints.
 * `status` discriminates between fresh submissions (`"accepted"`) and
 * de-duplication hits (`"already_running"`).
 */
export interface AsyncJobAccepted {
  job_id: string;
  status: 'accepted' | 'already_running';
  message?: string;
  estimated_seconds?: number;
}

/**
 * Response from `GET /api/admin/annotation_dates`. Each field is the most
 * recent successful run timestamp (ISO 8601) or `null` when the source has
 * never been run.
 */
export interface AnnotationDates {
  omim_update: string | null;
  mondo_update: string | null;
  hgnc_update: string | null;
  disease_ontology_update: string | null;
}

/**
 * Body for `PUT /api/admin/force_apply_ontology`.
 *
 * `blocked_job_id` is mandatory; `assigned_user_id` defaults to the requester
 * when omitted.
 */
export interface ForceApplyOntologyParams {
  blocked_job_id: string;
  assigned_user_id?: number;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

/**
 * PUT /api/admin/update_ontology_async
 * Mirrors api/endpoints/admin_endpoints.R:86 (handler `@put update_ontology_async`).
 *
 * Submits an async OMIM / disease-ontology update. Returns 202 with
 * `{ job_id, status: 'accepted' }` on a fresh submission, or
 * `{ job_id, status: 'already_running' }` on dedup. The job result on
 * `GET /api/jobs/<job_id>/status` may itself be a `"blocked"` outcome —
 * callers handle that via the force-apply flow below.
 *
 * Throws AxiosError on non-2xx (401/403, or 503 worker-pool capacity).
 */
export async function updateOntologyAsync(config?: AxiosRequestConfig): Promise<AsyncJobAccepted> {
  return apiClient.put<AsyncJobAccepted>('/api/admin/update_ontology_async', undefined, config);
}

/**
 * PUT /api/admin/force_apply_ontology
 * Mirrors api/endpoints/admin_endpoints.R:297 (handler `@put force_apply_ontology`).
 *
 * Force-applies a previously-blocked ontology update referenced by
 * `blocked_job_id`. Returns 202 with the new force-apply job's job_id.
 *
 * Throws AxiosError on non-2xx (404 if blocked_job_id unknown, 409 if the
 * referenced job was not blocked, 410 if the pending CSV expired or is
 * older than 48 hours).
 */
export async function forceApplyOntology(
  params: ForceApplyOntologyParams,
  config?: AxiosRequestConfig
): Promise<AsyncJobAccepted> {
  return apiClient.put<AsyncJobAccepted>('/api/admin/force_apply_ontology', undefined, {
    ...config,
    params: { ...(config?.params as object | undefined), ...params },
  });
}

/**
 * PUT /api/admin/update_hgnc_data
 * Mirrors api/endpoints/admin_endpoints.R:601 (handler `@put update_hgnc_data`).
 *
 * Synchronously updates HGNC data and refreshes the `non_alt_loci_set` table.
 * This is a long-running operation (the handler streams progress to the
 * server but the response only arrives after the whole process completes).
 *
 * Throws AxiosError on non-2xx (500 with `{ error, details }` on transaction
 * failure).
 */
export async function updateHgncData(
  config?: AxiosRequestConfig
): Promise<{ status: string; message: string }> {
  return apiClient.put<{ status: string; message: string }>(
    '/api/admin/update_hgnc_data',
    undefined,
    config
  );
}
