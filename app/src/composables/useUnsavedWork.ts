// composables/useUnsavedWork.ts
/**
 * Lets an open editor keep its text when the session ends.
 *
 * An expired session redirects to the login page and unmounts the editor, so
 * whatever was typed has to be stored before that. Each editor registers a
 * function that stores its text; `useAuth` calls `flushUnsavedWork()` before it
 * clears the session, while the user is still known.
 *
 * This module imports nothing, so `useAuth` can use it without an import cycle.
 */

type SaveWork = () => void;

const registered = new Set<SaveWork>();

/** Registers `save` and returns the function that removes it again. */
export function registerUnsavedWork(save: SaveWork): () => void {
  registered.add(save);
  return () => registered.delete(save);
}

/** Runs every registered save. One that fails must not keep the user signed in. */
export function flushUnsavedWork(): void {
  for (const save of [...registered]) {
    try {
      save();
    } catch (error) {
      console.error('Could not keep unsaved work:', error);
    }
  }
}
