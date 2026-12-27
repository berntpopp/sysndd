// app/src/views/curate/composables/useCombinedStatusReview.ts
/**
 * Orchestrates the combined Status & Review modify flow (issues #36, #37).
 *
 * The combined modal lets a curator change BOTH the status and the review of
 * an entity in one step, with an optional Curator-gated direct-approval
 * toggle. Rather than invent a new combined endpoint, this composable
 * sequences the two existing write paths the standalone workflows already use:
 *
 *   1. Review  -> `useEntityMutations.submitReview()` (POST /api/review/create)
 *   2. Status  -> `useStatusForm.submitForm()`        (POST /api/status/create)
 *
 * Each write forwards `direct_approval` so the server approves the freshly
 * written row in the same request (Curator+ only; the server re-checks the
 * role). Submitting the review first means a direct-approved review becomes
 * primary before the status approval recomputes the entity's aggregate state.
 *
 * Only the dimensions that actually changed are submitted, so a curator can
 * edit just the status, just the review, or both. Direct-approval may still be
 * requested even when nothing else changed (re-approving the current rows).
 *
 * The two writes are separate requests, so the first can succeed while the
 * second fails. The message then says which part was saved, and a retry sends
 * only the part that is still missing.
 */

import { ref, computed, type Ref, type ComputedRef } from 'vue';
import { extractApiErrorMessage } from '@/utils/api-errors';

export interface CombinedReviewArgs {
  review_info: unknown;
  select_phenotype: string[];
  select_variation: string[];
  select_additional_references: string[];
  select_gene_reviews: string[];
  provenance_action_for?: (tag: string) => 'confirm' | undefined;
}

export interface SubmitReviewLike {
  (args: CombinedReviewArgs & { direct_approval?: boolean }): Promise<unknown>;
}

export interface SubmitStatusLike {
  (isUpdate: boolean, reReview: boolean, directApproval?: boolean): Promise<unknown>;
}

export interface CombinedSources {
  /** True when the review fields differ from the loaded snapshot. */
  hasReviewChanges: Ref<boolean> | ComputedRef<boolean>;
  /** True when the status fields differ from the loaded snapshot. */
  hasStatusChanges: Ref<boolean> | ComputedRef<boolean>;
  /** Snapshot of the current review selections for the review submit. */
  getReviewArgs: () => CombinedReviewArgs;
  submitReview: SubmitReviewLike;
  submitStatus: SubmitStatusLike;
}

export interface UseCombinedStatusReviewOptions {
  onToast?: (...args: unknown[]) => void;
  onAnnounce?: (msg: string, politeness?: 'polite' | 'assertive') => void;
  /** Marks the shared submit spinner (`useEntityMutations.setSubmittingState`). */
  setSubmittingState?: (state: 'combined' | null) => void;
}

export function useCombinedStatusReview(
  sources: CombinedSources,
  options: UseCombinedStatusReviewOptions = {}
) {
  const { onToast, onAnnounce, setSubmittingState } = options;

  // Curator-gated; defaults off so the cheap path is a plain submit.
  const directApproval = ref(false);

  const hasAnyChange = computed(
    () => sources.hasReviewChanges.value || sources.hasStatusChanges.value
  );

  /** True when there is something to do (a change, or a re-approval request). */
  const canSubmit = computed(() => hasAnyChange.value || directApproval.value);

  /**
   * The review a previous attempt already saved. It counts as saved only while
   * the form still holds the same review; further edits need a new row.
   */
  let savedReview: { signature: string; approved: boolean } | null = null;

  function signatureOf(args: CombinedReviewArgs): string {
    const confirmed = args.select_variation.filter((tag) => args.provenance_action_for?.(tag));
    return JSON.stringify([args, confirmed]);
  }

  function isReviewSaved(signature: string, approve: boolean): boolean {
    return savedReview?.signature === signature && (savedReview.approved || !approve);
  }

  /** False once a submit saved the review and only the status is still open. */
  function hasUnsavedReview(): boolean {
    return (
      sources.hasReviewChanges.value && !isReviewSaved(signatureOf(sources.getReviewArgs()), false)
    );
  }

  function reset(): void {
    directApproval.value = false;
    savedReview = null;
  }

  /**
   * Submit the combined form. Returns true on success, false on a no-op (so
   * the caller can close the workflow without firing a success toast).
   * Rejects when a write fails, after telling the curator which part failed.
   */
  async function submit(): Promise<boolean> {
    if (!canSubmit.value) {
      return false;
    }

    setSubmittingState?.('combined');
    const approve = directApproval.value;
    let failedPart: 'review' | 'status' = 'review';

    try {
      // 1. Review first so a direct-approved review is primary before the
      //    status approval recomputes the entity's aggregate state.
      if (sources.hasReviewChanges.value || approve) {
        const args = sources.getReviewArgs();
        const signature = signatureOf(args);
        if (!isReviewSaved(signature, approve)) {
          await sources.submitReview({ ...args, direct_approval: approve });
          savedReview = { signature, approved: approve };
        }
      }

      // 2. Status second. `isUpdate=false` mirrors the standalone status flow
      //    (the modify path always POSTs a new status row).
      failedPart = 'status';
      if (sources.hasStatusChanges.value || approve) {
        await sources.submitStatus(false, false, approve);
      }
    } catch (e) {
      const reason = extractApiErrorMessage(e, 'Unknown error');
      const outcome =
        failedPart === 'review'
          ? 'The review was not saved.'
          : savedReview
            ? 'The review was saved, but the status was not. Submit again to save the status.'
            : 'The status was not saved.';
      onToast?.(`${outcome} ${reason}`, 'Error', 'danger');
      onAnnounce?.('Failed to submit status & review', 'assertive');
      throw e;
    } finally {
      setSubmittingState?.(null);
    }

    const msg = approve
      ? 'Status & review submitted and approved'
      : 'Status & review submitted successfully';
    onToast?.(msg, 'Success', 'success');
    onAnnounce?.(msg);
    return true;
  }

  return {
    directApproval,
    hasAnyChange,
    canSubmit,
    hasUnsavedReview,
    submit,
    reset,
  };
}

export default useCombinedStatusReview;
