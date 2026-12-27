// views/curate/composables/useEditorDiscardGuard.ts
/**
 * The unsaved-changes guard for the edit modals of the approval pages.
 *
 * Closing a dirty editor must ask first; a clean one closes and forgets its
 * row. An editor is closed only once the modal really goes away: resetting it
 * while the question is still open would drop the curator's edits and clear the
 * dirty flag, so the modal would then close silently.
 */

import { ref } from 'vue';
import type { Ref } from 'vue';
import type { ModalHideEvent } from '@/utils/modalEvents';

export interface GuardedEditor {
  isDirty: Readonly<Ref<boolean>>;
  /** Forgets the loaded row and all edits. */
  close: () => void;
  /** Hides the editor's modal. */
  hide: () => void;
}

export function useEditorDiscardGuard<Name extends string>(editors: Record<Name, GuardedEditor>) {
  const pendingDiscardTarget = ref(null) as Ref<Name | null>;
  const confirmDiscardDialog = ref<{ show: () => void; hide: () => void } | null>(null);

  function onEditorHide(name: Name, event: ModalHideEvent): void {
    const editor = editors[name];
    if (!editor.isDirty.value) {
      editor.close();
      return;
    }
    event.preventDefault();
    pendingDiscardTarget.value = name;
    confirmDiscardDialog.value?.show();
  }

  function onConfirmDiscard(): void {
    const name = pendingDiscardTarget.value;
    pendingDiscardTarget.value = null;
    if (!name) return;
    editors[name].close();
    editors[name].hide();
  }

  function onKeepEditing(): void {
    pendingDiscardTarget.value = null;
  }

  return {
    pendingDiscardTarget,
    confirmDiscardDialog,
    onEditorHide,
    onConfirmDiscard,
    onKeepEditing,
  };
}

export default useEditorDiscardGuard;
