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
  makeToast: (message: unknown, title?: string, variant?: string) => void;
  announce: (message: string, politeness?: 'polite' | 'assertive') => void;
  hideModal: (id: string) => void;
  reload: () => unknown;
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
   * the older ones, so the server's own summary is shown to the curator.
   */
  function confirmAll(
    modalId: string,
    action: () => Promise<{ data?: { message?: string | string[] } }>,
    messages: { fallback: string; failure: string }
  ): Promise<boolean> {
    return confirm(
      modalId,
      async () => {
        const response = await action();
        const message = [response.data?.message].flat()[0] || messages.fallback;
        makeToast(message, 'Success', 'success');
        announce(message);
      },
      { failure: messages.failure }
    );
  }

  return { confirming, confirm, confirmAll };
}

export default useApprovalConfirm;
