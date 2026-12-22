// views/curate/composables/useApprovalStatusEditor.ts
/**
 * The "Edit Status" modal shared by the ApproveReview and ApproveStatus pages:
 * load one status row, edit it, save it. `useEditSession` keeps the save on the
 * row that was opened and blocks it until that row has loaded.
 */

import { computed, ref } from 'vue';
import type { AxiosInstance } from 'axios';
import type { StatusInfoShape } from '@/components/review/EditStatusModal.vue';
import {
  fetchStatusDetail,
  submitStatusCreate,
  submitStatusUpdate,
} from '@/composables/review/useReviewApprovalActions';
import Status from '@/assets/js/classes/submission/submissionStatus';
import { isOutdatedRecordError } from '@/utils/api-errors';
import {
  hasStatusSnapshotChanges,
  type StatusLoadedSnapshot,
} from '../utils/reviewApprovalSnapshots';
import { statusInfoDraftSource } from './editorDraftSources';
import { useEditorDraft } from './useEditorDraft';
import { useEditSession } from './useEditSession';

export interface ApprovalEditorOptions {
  getAxios: () => AxiosInstance;
  makeToast: (message: unknown, title?: string, variant?: string, autoHide?: boolean) => void;
  announce: (message: string, politeness?: 'polite' | 'assertive') => void;
  hide: () => void;
  onSaved: () => unknown;
}

const emptyStatus = () => new Status() as unknown as StatusInfoShape;

export function useApprovalStatusEditor(options: ApprovalEditorOptions) {
  const { getAxios, makeToast, announce, hide, onSaved } = options;

  const session = useEditSession<number>();
  const status_info = ref<StatusInfoShape>(emptyStatus());
  const statusLoadedData = ref<StatusLoadedSnapshot | null>(null);

  const hasStatusChanges = computed<boolean>(() =>
    hasStatusSnapshotChanges(status_info.value, statusLoadedData.value)
  );

  const statusDraft = useEditorDraft({
    ...statusInfoDraftSource(status_info, hasStatusChanges),
    session,
    record: () => ({ entityId: status_info.value.entity_id, recordId: session.target.value }),
    makeToast,
  });

  function closeStatus(): void {
    if (!session.close()) return;
    status_info.value = emptyStatus();
    statusLoadedData.value = null;
  }

  async function loadStatusInfo(statusId: number): Promise<void> {
    closeStatus();
    try {
      await session.open(statusId, async (id, request) => {
        const loaded = await fetchStatusDetail(getAxios(), id);
        if (!request.isCurrent()) return;
        status_info.value = loaded.statusInfo as StatusInfoShape;
        statusLoadedData.value = loaded.snapshot;
      });
    } catch (e) {
      makeToast(e, 'Error', 'danger');
    }
  }

  function writeStatus(statusId: number): Promise<unknown> {
    const { entity_id, category_id, comment, problematic, status_approved } = status_info.value;
    const payload = { status_id: statusId, entity_id, category_id, comment, problematic };
    // An approved status is published: a change to it starts a new pending row.
    return status_approved === 1
      ? submitStatusCreate(getAxios(), payload)
      : submitStatusUpdate(getAxios(), payload);
  }

  async function submitStatusChange(): Promise<void> {
    if (!session.canSave.value) return;
    if (!hasStatusChanges.value) {
      closeStatus();
      hide();
      return;
    }
    try {
      if (!(await session.save(writeStatus))) return;
    } catch (e) {
      makeToast(e, 'Error', 'danger');
      announce('Error submitting status', 'assertive');
      // The editor keeps the text; the queue behind it shows the current state.
      if (isOutdatedRecordError(e)) void onSaved();
      return;
    }
    const message = 'The new status for this entity has been submitted successfully.';
    makeToast(message, 'Success', 'success');
    announce(message);
    closeStatus();
    hide();
    void onSaved();
  }

  return {
    status_info,
    statusLoadedData,
    hasStatusChanges,
    statusDraft,
    statusSession: session,
    loadStatusInfo,
    submitStatusChange,
    closeStatus,
  };
}

export default useApprovalStatusEditor;
