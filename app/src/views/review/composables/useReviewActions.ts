// app/src/views/review/composables/useReviewActions.ts
//
// W6 of v11.1 finish-hardening — re-review mutation composable for
// `Review.vue`.
//
// Owns the `/api/re_review/*` mutations:
//   - `submitReReviewEntity(id)`        → `PUT /api/re_review/submit`
//   - `approveEntity(id, params)`       → `PUT /api/re_review/approve/:id`
//   - `unsubmitEntity(id)`              → `PUT /api/re_review/unsubmit/:id`
//   - `refuseEntity(id, reason)`        → `PUT /api/re_review/refuse/:id`
//   - `applyForBatch()`                 → `GET /api/re_review/batch/apply`
//
// Does NOT own the wizard's form submissions — those stay in the
// `useReviewForm` / `useStatusForm` composables. Those have their own
// loading/saving state. This composable only exposes a single `mutating`
// flag covering the re-review-level mutations.
//
// Every mutation resolves true on success and false after a failure it has
// already reported, so the caller can keep its modal open and must not show a
// success message.

import { ref, type Ref } from 'vue';
import { isOutdatedRecordError } from '@/utils/api-errors';
import {
  applyForReReviewBatch,
  approveReReview,
  refuseReReview,
  submitReReview,
  unsubmitReReview,
} from '@/api/re_review';

// ---------------------------------------------------------------------------
// Types
// ---------------------------------------------------------------------------

/** What to approve. An item that is not approved here is left as it is. */
export interface ApproveDecision {
  status_ok: boolean;
  review_ok: boolean;
}

export interface UseReviewActionsOptions {
  /** Optional error sink — called once per rejected mutation. */
  onError?: (err: unknown) => void;
}

export interface UseReviewActions {
  /** True while any mutation is in flight. */
  mutating: Ref<boolean>;

  /** True when the last mutation failed because the row changed on the server. */
  outdated: Ref<boolean>;

  /** PUT /api/re_review/submit with submit_json. */
  submitReReviewEntity: (re_review_entity_id: number | string) => Promise<boolean>;

  /**
   * PUT /api/re_review/approve/:id. Only the chosen items are sent, and no
   * request is made (resolves false) when neither is chosen.
   */
  approveEntity: (
    re_review_entity_id: number | string,
    decision: ApproveDecision
  ) => Promise<boolean>;

  /** PUT /api/re_review/unsubmit/:id. */
  unsubmitEntity: (re_review_entity_id: number | string) => Promise<boolean>;

  /** PUT /api/re_review/refuse/:id with an optional reason (issue #54). */
  refuseEntity: (re_review_entity_id: number | string, reason?: string | null) => Promise<boolean>;

  /** GET /api/re_review/batch/apply (email send). */
  applyForBatch: () => Promise<boolean>;
}

// ---------------------------------------------------------------------------
// Composable
// ---------------------------------------------------------------------------

export function useReviewActions(options: UseReviewActionsOptions = {}): UseReviewActions {
  const { onError } = options;
  const mutating = ref(false);
  const outdated = ref(false);

  function reportError(err: unknown): void {
    if (onError) onError(err);
  }

  async function run(mutation: () => Promise<unknown>): Promise<boolean> {
    mutating.value = true;
    outdated.value = false;
    try {
      await mutation();
      return true;
    } catch (err) {
      outdated.value = isOutdatedRecordError(err);
      reportError(err);
      return false;
    } finally {
      mutating.value = false;
    }
  }

  const submitReReviewEntity = (re_review_entity_id: number | string): Promise<boolean> =>
    run(() => submitReReview({ submit_json: { re_review_entity_id, re_review_submitted: 1 } }));

  async function approveEntity(
    re_review_entity_id: number | string,
    decision: ApproveDecision
  ): Promise<boolean> {
    const chosen: Partial<ApproveDecision> = {};
    if (decision.status_ok) chosen.status_ok = true;
    if (decision.review_ok) chosen.review_ok = true;
    if (Object.keys(chosen).length === 0) return false;
    return run(() => approveReReview(re_review_entity_id, chosen));
  }

  const unsubmitEntity = (re_review_entity_id: number | string): Promise<boolean> =>
    run(() => unsubmitReReview(re_review_entity_id));

  const refuseEntity = (
    re_review_entity_id: number | string,
    reason?: string | null
  ): Promise<boolean> => {
    const trimmed = typeof reason === 'string' ? reason.trim() : '';
    return run(() => refuseReReview(re_review_entity_id, { reason: trimmed || null }));
  };

  const applyForBatch = (): Promise<boolean> => run(() => applyForReReviewBatch());

  return {
    mutating,
    outdated,
    submitReReviewEntity,
    approveEntity,
    unsubmitEntity,
    refuseEntity,
    applyForBatch,
  };
}

export default useReviewActions;
