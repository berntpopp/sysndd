// views/curate/composables/useApprovalConfirm.ts
/**
 * Runs the action behind an approve/dismiss confirmation dialog.
 *
 * The dialog stays open and the failure is shown when the request fails, so the
 * curator can retry or cancel; it closes and the queue reloads only after the
 * action succeeded. One action runs at a time.
 */

import { ref } from 'vue';

export interface UseApprovalConfirmOptions {
  makeToast: (message: unknown, title?: string, variant?: string, autoHide?: boolean) => void;
  announce: (message: string, politeness?: 'polite' | 'assertive') => void;
  hideModal: (id: string) => void;
  reload: () => unknown;
}

interface ApproveAllResponse {
  message?: string | string[];
  /** Older pending rows that were dismissed in favour of the newest one. */
  skipped?: Array<{ entity_id: number }>;
}

const MAX_NAMED = 10;

/** `sysndd:1, sysndd:2`, or `''` when nothing was dismissed. */
function dismissedEntities(skipped: ApproveAllResponse['skipped'] = []): string {
  const names = [...new Set(skipped.map((row) => `sysndd:${row.entity_id}`))];
  const more = names.length - MAX_NAMED;
  return names.slice(0, MAX_NAMED).join(', ') + (more > 0 ? ` and ${more} more` : '');
}

export function useApprovalConfirm(options: UseApprovalConfirmOptions) {
  const { makeToast, announce, hideModal, reload } = options;
  const confirming = ref(false);

  async function confirm(
    modalId: string,
    action: () => Promise<unknown>,
    messages: { success?: string; failure: string }
  ): Promise<boolean> {
    if (confirming.value) return false;
    confirming.value = true;
    try {
      await action();
    } catch (e) {
      makeToast(e, 'Error', 'danger');
      announce(messages.failure, 'assertive');
      return false;
    } finally {
      confirming.value = false;
    }
    hideModal(modalId);
    if (messages.success) announce(messages.success);
    void reload();
    return true;
  }

  /**
   * "Approve all" approves the newest pending row of each entity and dismisses
   * the older ones. The server's summary is shown with the entities concerned,
   * and stays on screen when something was dismissed.
   */
  function confirmAll(
    modalId: string,
    action: () => Promise<{ data?: ApproveAllResponse }>,
    messages: { fallback: string; failure: string }
  ): Promise<boolean> {
    return confirm(
      modalId,
      async () => {
        const response = await action();
        const message = [response.data?.message].flat()[0] || messages.fallback;
        const dismissed = dismissedEntities(response.data?.skipped);
        const summary = dismissed
          ? `${message} Entities with a dismissed row: ${dismissed}.`
          : message;
        makeToast(summary, 'Success', 'success', !dismissed);
        announce(summary);
      },
      { failure: messages.failure }
    );
  }

  return { confirming, confirm, confirmAll };
}

export default useApprovalConfirm;
