// views/curate/composables/useEditSession.ts
/**
 * One open-edit-save cycle for a curation editor.
 *
 * Every review/status editor has to keep the same promises, so they live here:
 * - the row being edited is captured when the editor opens and handed to the
 *   save, so a save can never land on another row;
 * - nothing can be saved until that row has finished loading;
 * - a second save cannot start while one is running;
 * - a failed save rejects and leaves the session open, so the caller keeps the
 *   editor and what was typed.
 *
 * The session knows nothing about forms, modals or toasts.
 */

import { computed, ref, shallowRef } from 'vue';
import { createFormLoadOwner, isAbortError, type FormLoadRequest } from './formLoadOwnership';

export type EditPhase = 'idle' | 'loading' | 'ready' | 'failed';

export function useEditSession<Target>() {
  const target = shallowRef<Target | null>(null);
  const phase = ref<EditPhase>('idle');
  const saving = ref(false);
  const owner = createFormLoadOwner();
  const savedCallbacks: Array<() => void> = [];

  const loading = computed(() => phase.value === 'loading');
  const failed = computed(() => phase.value === 'failed');
  const canSave = computed(() => phase.value === 'ready' && !saving.value);

  /**
   * Captures `nextTarget` and loads it. Resolves true once this target is ready
   * to edit, and false when a newer `open()`, a `close()` or a running save
   * made the call irrelevant. Rejects when the load fails.
   */
  async function open(
    nextTarget: Target,
    load: (target: Target, request: FormLoadRequest) => Promise<unknown>
  ): Promise<boolean> {
    if (saving.value) return false;
    const request = owner.begin();
    target.value = nextTarget;
    phase.value = 'loading';
    try {
      await load(nextTarget, request);
    } catch (error) {
      if (!request.isCurrent() || isAbortError(error)) return false;
      phase.value = 'failed';
      owner.finish(request);
      throw error;
    }
    if (!request.isCurrent()) return false;
    phase.value = 'ready';
    owner.finish(request);
    return true;
  }

  /**
   * Runs `write` for the captured target. Resolves false without calling it
   * when there is nothing ready to save or a save is already running.
   */
  async function save(write: (target: Target) => Promise<unknown>): Promise<boolean> {
    const current = target.value;
    if (!canSave.value || current === null) return false;
    saving.value = true;
    try {
      await write(current);
      savedCallbacks.forEach((callback) => callback());
      return true;
    } finally {
      saving.value = false;
    }
  }

  /** Calls `callback` after every successful save, while the target is still set. */
  function onSaved(callback: () => void): void {
    savedCallbacks.push(callback);
  }

  /** Drops the target and any running load. Refused while a save is running. */
  function close(): boolean {
    if (saving.value) return false;
    owner.cancel();
    target.value = null;
    phase.value = 'idle';
    return true;
  }

  return { target, phase, loading, failed, saving, canSave, open, save, onSaved, close };
}

export type EditSession<Target> = ReturnType<typeof useEditSession<Target>>;

export default useEditSession;
