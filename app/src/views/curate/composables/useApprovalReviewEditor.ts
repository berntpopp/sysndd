// views/curate/composables/useApprovalReviewEditor.ts
/**
 * The "Edit Review" modal of the ApproveReview page: load one review with its
 * phenotypes, variation terms and publications, edit it, save it.
 * `useEditSession` keeps the save on the review that was opened and blocks it
 * until that review has loaded.
 */

import { computed, ref, watch, type Ref } from 'vue';
import type { ReviewInfoShape } from '@/components/review/EditReviewModal.vue';
import {
  fetchReviewDetail,
  submitReviewUpdate,
} from '@/composables/review/useReviewApprovalActions';
import {
  arraysAreEqual,
  sanitizePMID as sanitizeInput,
} from '@/composables/review/useReviewHelpers';
import Review from '@/assets/js/classes/submission/submissionReview';
import { isOutdatedRecordError } from '@/utils/api-errors';
import {
  hasReviewSnapshotChanges,
  type ReviewLoadedSnapshot,
} from '../utils/reviewApprovalSnapshots';
import type { ApprovalEditorOptions } from './useApprovalStatusEditor';
import useApproveReviewProvenance from './useApproveReviewProvenance';
import { reviewRefsDraftSource } from './editorDraftSources';
import { useEditorDraft } from './useEditorDraft';
import { useEditSession } from './useEditSession';

const emptyReview = () => new Review() as unknown as ReviewInfoShape;

export function useApprovalReviewEditor(options: ApprovalEditorOptions) {
  const { getAxios, makeToast, announce, hide, onSaved } = options;

  const session = useEditSession<number>();
  const review_info = ref<ReviewInfoShape>(emptyReview());
  const select_phenotype = ref<string[]>([]);
  const select_variation = ref<string[]>([]);
  const select_additional_references = ref<string[]>([]);
  const select_gene_reviews = ref<string[]>([]);
  const reviewLoadedData = ref<ReviewLoadedSnapshot | null>(null);
  const provenance = useApproveReviewProvenance(select_variation); // #612

  const hasReviewChanges = computed<boolean>(
    () =>
      hasReviewSnapshotChanges(
        {
          synopsis: review_info.value.synopsis,
          comment: review_info.value.comment,
          phenotypes: select_phenotype.value,
          variationOntology: select_variation.value,
          publications: select_additional_references.value,
          genereviews: select_gene_reviews.value,
        },
        reviewLoadedData.value
      ) || provenance.hasPendingConfirmations.value // #612
  );

  // PMIDs are typed as free text, so strip whitespace as soon as a tag changes.
  const sanitizeTags = (tags: Ref<string[]>) =>
    watch(
      tags,
      (val) => {
        const sanitized = val.map(sanitizeInput);
        if (!arraysAreEqual(val, sanitized)) tags.value = sanitized;
      },
      { deep: true }
    );
  sanitizeTags(select_additional_references);
  sanitizeTags(select_gene_reviews);

  const reviewDraft = useEditorDraft({
    ...reviewRefsDraftSource({
      info: review_info,
      phenotypes: select_phenotype,
      variationOntology: select_variation,
      variationConfirmed: provenance.confirmedTags,
      publications: select_additional_references,
      genereviews: select_gene_reviews,
    }),
    isDirty: () => hasReviewChanges.value,
    session,
    record: () => ({ entityId: review_info.value.entity_id, recordId: session.target.value }),
    makeToast,
  });

  function closeReview(): void {
    if (!session.close()) return;
    review_info.value = emptyReview();
    select_phenotype.value = [];
    select_variation.value = [];
    select_additional_references.value = [];
    select_gene_reviews.value = [];
    reviewLoadedData.value = null;
    provenance.reset();
  }

  async function loadReviewInfo(reviewId: number): Promise<void> {
    closeReview();
    try {
      await session.open(reviewId, async (id, request) => {
        const loaded = await fetchReviewDetail(getAxios(), id);
        if (!request.isCurrent()) return;
        review_info.value = loaded.reviewInfo as ReviewInfoShape;
        select_phenotype.value = loaded.selectPhenotype;
        select_variation.value = loaded.selectVariation;
        select_additional_references.value = loaded.selectAdditionalReferences;
        select_gene_reviews.value = loaded.selectGeneReviews;
        reviewLoadedData.value = loaded.snapshot;
        void provenance.load(loaded.reviewInfo?.entity_id); // #612 (best-effort)
      });
    } catch (e) {
      makeToast(e, 'Error', 'danger');
    }
  }

  const writeReview = (reviewId: number) =>
    submitReviewUpdate(getAxios(), {
      reviewInfo: { ...review_info.value, review_id: reviewId },
      selectPhenotype: select_phenotype.value,
      selectVariation: select_variation.value,
      provenanceActionFor: provenance.actionFor, // #612
      selectAdditionalReferences: select_additional_references.value,
      selectGeneReviews: select_gene_reviews.value,
      sanitize: sanitizeInput,
    });

  async function submitReviewChange(): Promise<void> {
    if (!session.canSave.value) return;
    if (!hasReviewChanges.value) {
      closeReview();
      hide();
      return;
    }
    try {
      if (!(await session.save(writeReview))) return;
    } catch (e) {
      makeToast(e, 'Error', 'danger');
      announce('Error submitting review', 'assertive');
      // The editor keeps the text; the queue behind it shows the current state.
      if (isOutdatedRecordError(e)) void onSaved();
      return;
    }
    const message = 'The new review for this entity has been submitted successfully.';
    makeToast(message, 'Success', 'success');
    announce(message);
    closeReview();
    hide();
    void onSaved();
  }

  return {
    review_info,
    select_phenotype,
    select_variation,
    select_additional_references,
    select_gene_reviews,
    reviewLoadedData,
    reviewDraft,
    variationZones: provenance.zones, // #612
    hasReviewChanges,
    reviewSession: session,
    loadReviewInfo,
    submitReviewChange,
    closeReview,
  };
}

export default useApprovalReviewEditor;
