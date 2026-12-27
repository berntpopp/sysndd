// views/curate/composables/useDiscardPrompt.ts
/**
 * Holds back an action that would throw away unsaved edits until the curator
 * has answered the "Unsaved Changes" dialog.
 *
 * `ask()` keeps one pending question. "Discard" runs the held action, "Keep
 * editing" runs the optional undo (for example, putting the previous label back
 * into a search box). The caller shows the dialog while `discardPending`.
 */

import { ref } from 'vue';

export function useDiscardPrompt() {
  const discardPending = ref(false);
  let onDiscard: (() => unknown) | null = null;
  let onKeep: (() => unknown) | null = null;

  function ask(discard: () => unknown, keep: (() => unknown) | null = null): void {
    onDiscard = discard;
    onKeep = keep;
    discardPending.value = true;
  }

  function settle(action: (() => unknown) | null): void {
    discardPending.value = false;
    onDiscard = null;
    onKeep = null;
    action?.();
  }

  return {
    discardPending,
    ask,
    confirmDiscard: () => settle(onDiscard),
    cancelDiscard: () => settle(onKeep),
  };
}

export default useDiscardPrompt;
