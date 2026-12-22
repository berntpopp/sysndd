// app/src/views/review/composables/useReviewDrafts.ts
/** The unsaved text of the two editors on the re-review page (`useEditorDraft`). */

import {
  reviewFormDraftSource,
  statusFormDraftSource,
} from '@/views/curate/composables/editorDraftSources';
import useEditorDraft, { type DraftToast } from '@/views/curate/composables/useEditorDraft';
import type { EditSession } from '@/views/curate/composables/useEditSession';
import type useReviewForm from '@/views/curate/composables/useReviewForm';
import type useStatusForm from '@/views/curate/composables/useStatusForm';

type QueueRowSession = EditSession<{ entity_id?: unknown }>;

export function useReviewDrafts(deps: {
  reviewEdit: QueueRowSession;
  statusEdit: QueueRowSession;
  reviewForm: ReturnType<typeof useReviewForm>;
  statusForm: ReturnType<typeof useStatusForm>;
  makeToast: DraftToast;
}) {
  const { reviewEdit, statusEdit, reviewForm, statusForm, makeToast } = deps;
  return {
    reviewDraft: useEditorDraft({
      ...reviewFormDraftSource(reviewForm),
      session: reviewEdit,
      record: () => ({
        entityId: reviewEdit.target.value?.entity_id,
        recordId: reviewForm.reviewId.value,
      }),
      makeToast,
    }),
    statusDraft: useEditorDraft({
      ...statusFormDraftSource(statusForm),
      session: statusEdit,
      record: () => ({
        entityId: statusEdit.target.value?.entity_id,
        recordId: statusForm.formData.status_id,
      }),
      makeToast,
    }),
  };
}

export default useReviewDrafts;
