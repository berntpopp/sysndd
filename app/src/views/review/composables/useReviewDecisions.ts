// app/src/views/review/composables/useReviewDecisions.ts
/**
 * The confirmed re-review actions of `Review.vue`: submit, approve, refuse,
 * return to the reviewer, apply for a batch. Every one of them asks in a dialog
 * first and follows the same rules:
 *
 * - success is announced and the dialog closes only when the request worked;
 * - the row an action took out of the queue disappears at once, not only after
 *   a reload that may fail: a finished row that stays listed invites a second
 *   decision on it;
 * - when the server says that the row changed meanwhile, its reason is shown,
 *   the dialog closes and the queue reloads, because a retry cannot help.
 */

import type { Ref } from 'vue';
import type { useReviewActions } from './useReviewActions';
import type { ModalTargetRow } from './useReviewModals';

export type DecisionDialog = 'submitModalRef' | 'approveModalRef' | 'refuseModalRef';

export interface UseReviewDecisionsDeps {
  actions: ReturnType<typeof useReviewActions>;
  /** The queue row the open dialog is about. */
  entity: Ref<ModalTargetRow[]>;
  review_approved: Ref<boolean>;
  status_approved: Ref<boolean>;
  refuse_reason: Ref<string>;
  makeToast: (message: unknown, title?: string, variant?: 'success' | 'danger') => void;
  announce: (message: string, politeness?: 'polite' | 'assertive') => void;
  hideDialog: (ref: DecisionDialog) => void;
  removeRow: (reReviewEntityId: unknown) => void;
  reload: () => Promise<void>;
}

interface ActionMessages {
  success: string;
  failure: string;
  dialog?: DecisionDialog;
  /** The row that leaves this queue when the action worked. */
  rowId?: unknown;
}

export function useReviewDecisions(deps: UseReviewDecisionsDeps) {
  const { actions, entity, review_approved, status_approved, refuse_reason } = deps;

  /** Runs one action and resolves whether it went through. */
  async function run(action: () => Promise<boolean>, messages: ActionMessages): Promise<boolean> {
    const { success, failure, dialog, rowId } = messages;
    if (actions.mutating.value) return false;
    const done = await action();
    if (done) {
      deps.makeToast(success, 'Success', 'success');
      deps.announce(success);
      if (rowId !== undefined) deps.removeRow(rowId);
    } else {
      // `useReviewActions` has already shown the reason.
      deps.announce(failure, 'assertive');
      if (!actions.outdated.value) return false;
    }
    if (dialog) deps.hideDialog(dialog);
    await deps.reload();
    return done;
  }

  const targetId = () => entity.value[0].re_review_entity_id as number;

  async function handleSubmitOk(): Promise<void> {
    const rowId = targetId();
    await run(() => actions.submitReReviewEntity(rowId), {
      success: 'Re-review submitted for approval',
      failure: 'Failed to submit re-review',
      dialog: 'submitModalRef',
      rowId,
    });
  }

  async function handleApproveOk(): Promise<void> {
    const decision = { status_ok: status_approved.value, review_ok: review_approved.value };
    if (!decision.status_ok && !decision.review_ok) return;
    const row = entity.value[0];
    const rowId = targetId();
    const approved = [decision.review_ok && 'Review', decision.status_ok && 'Status']
      .filter(Boolean)
      .join(' and ');
    // The approval closes the re-review row, so say where the other draft went.
    const other = decision.review_ok ? 'status' : 'review';
    const draftLeft =
      !(decision.review_ok && decision.status_ok) && Number(row[`re_review_${other}_saved`]) === 1
        ? `. The ${other} draft is still pending on the Approve ${other} page`
        : '';
    await run(() => actions.approveEntity(rowId, decision), {
      success: `${approved} approved${draftLeft}`,
      failure: 'Failed to approve re-review',
      dialog: 'approveModalRef',
      rowId,
    });
  }

  async function handleRefuseOk(): Promise<void> {
    const rowId = targetId();
    const refused = await run(() => actions.refuseEntity(rowId, refuse_reason.value), {
      success: 'Re-review refused and flagged for specialist',
      failure: 'Failed to refuse re-review',
      dialog: 'refuseModalRef',
      rowId,
    });
    if (refused) refuse_reason.value = '';
  }

  async function handleUnsetSubmission(): Promise<void> {
    const rowId = targetId();
    await run(() => actions.unsubmitEntity(rowId), {
      success: 'Re-review returned to the reviewer',
      failure: 'Failed to return the re-review',
      dialog: 'approveModalRef',
      rowId,
    });
  }

  async function newBatchApplication(): Promise<void> {
    await run(() => actions.applyForBatch(), {
      success: 'Batch application sent successfully',
      failure: 'Failed to send batch application',
    });
  }

  return {
    handleSubmitOk,
    handleApproveOk,
    handleRefuseOk,
    handleUnsetSubmission,
    newBatchApplication,
  };
}

export default useReviewDecisions;
