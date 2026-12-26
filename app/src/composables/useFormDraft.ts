// composables/useFormDraft.ts
/**
 * Composable for form draft auto-save functionality.
 * Persists form state to localStorage with automatic save and restore.
 *
 * Features:
 * - Auto-save on changes (debounced)
 * - Draft detection on page load
 * - Restore from draft
 * - Clear draft after successful submission
 *
 * A draft belongs to the user who opened the form: its key carries the user id,
 * so the next person on a shared browser is never offered it. Without a user
 * nothing is stored. A change that still waits for its debounce is stored when the
 * session ends.
 */

import { ref, computed, onUnmounted } from 'vue';
import { useAuth } from '@/composables/useAuth';
import { registerUnsavedWork } from '@/composables/useUnsavedWork';

export interface DraftMetadata {
  savedAt: number;
  formKey: string;
}

export interface DraftData<T> {
  metadata: DraftMetadata;
  data: T;
}

const STORAGE_PREFIX = 'sysndd_draft_';
/**
 * Keys written before drafts carried a user id. Nobody can tell whose text they
 * hold, so they are removed instead of being offered to whoever comes next.
 */
const OWNERLESS_FORM_KEYS = ['create-entity', 'review-form-new', 'status-form-new'];
const AUTO_SAVE_DELAY = 30000; // 30 seconds
const DEBOUNCE_DELAY = 2000; // 2 seconds after last change

/**
 * Format relative time for display
 */
export function formatRelativeTime(timestamp: number): string {
  const now = Date.now();
  const diff = now - timestamp;
  const seconds = Math.floor(diff / 1000);
  const minutes = Math.floor(seconds / 60);
  const hours = Math.floor(minutes / 60);
  const days = Math.floor(hours / 24);

  if (days > 0) return `${days} day${days > 1 ? 's' : ''} ago`;
  if (hours > 0) return `${hours} hour${hours > 1 ? 's' : ''} ago`;
  if (minutes > 0) return `${minutes} min${minutes > 1 ? 's' : ''} ago`;
  return 'just now';
}

/**
 * Check if draft is stale (older than 7 days)
 */
function isDraftStale(timestamp: number): boolean {
  const sevenDaysMs = 7 * 24 * 60 * 60 * 1000;
  return Date.now() - timestamp > sevenDaysMs;
}

/** Text of other people's sessions must not stay in a shared browser for ever. */
export function removeStaleDrafts(): void {
  const keys = Array.from({ length: localStorage.length }, (_, index) => localStorage.key(index));
  for (const key of keys) {
    if (!key?.startsWith(STORAGE_PREFIX)) continue;
    try {
      const { metadata } = JSON.parse(localStorage.getItem(key) ?? '') as DraftData<unknown>;
      if (isDraftStale(metadata.savedAt)) localStorage.removeItem(key);
    } catch {
      localStorage.removeItem(key);
    }
  }
}

export interface UseFormDraftOptions {
  /** Whose draft it is. Default: whoever was signed in when the form opened. */
  ownerId?: () => number | undefined;
}

/**
 * Main composable for form draft management
 * @param formKeyInput - Unique key for this form (e.g., 'create-entity'), or a
 *   function when one form edits different records in turn
 */
export default function useFormDraft<T>(
  formKeyInput: string | (() => string),
  options: UseFormDraftOptions = {}
) {
  const currentFormKey = typeof formKeyInput === 'function' ? formKeyInput : () => formKeyInput;
  // Fixed here: another tab can end or replace the session while the form stays
  // open, and the typed text must neither get lost nor go to the next user.
  const openedBy = useAuth().user.value?.user_id?.[0];
  const ownerId = options.ownerId ?? (() => openedBy);
  const storageKey = (): string | null => {
    const userId = ownerId();
    return userId === undefined ? null : `${STORAGE_PREFIX}user-${userId}_${currentFormKey()}`;
  };
  const readStored = (): string | null => {
    const key = storageKey();
    return key === null ? null : localStorage.getItem(key);
  };
  OWNERLESS_FORM_KEYS.forEach((key) => localStorage.removeItem(`${STORAGE_PREFIX}${key}`));
  removeStaleDrafts();

  // State
  const hasDraft = ref(false);
  const lastSavedAt = ref<number | null>(null);
  const isSaving = ref(false);
  const autoSaveEnabled = ref(true);

  // Timers
  let autoSaveTimer: ReturnType<typeof setTimeout> | null = null;
  let debounceTimer: ReturnType<typeof setTimeout> | null = null;
  let scheduled: (() => void) | null = null;

  const cancelScheduledSave = () => {
    if (debounceTimer) clearTimeout(debounceTimer);
    debounceTimer = null;
    scheduled = null;
  };

  /**
   * Save data to localStorage. Text that was kept earlier keeps its `savedAt`.
   */
  const saveDraft = (data: T, savedAt = Date.now()): boolean => {
    const key = storageKey();
    if (key === null) return false;
    try {
      const draftData: DraftData<T> = {
        metadata: {
          savedAt,
          formKey: currentFormKey(),
        },
        data,
      };

      localStorage.setItem(key, JSON.stringify(draftData));
      lastSavedAt.value = draftData.metadata.savedAt;
      hasDraft.value = true;
      isSaving.value = false;
      return true;
    } catch (error) {
      console.error('Failed to save draft:', error);
      isSaving.value = false;
      return false;
    }
  };

  /**
   * Load draft from localStorage
   */
  const loadDraft = (): T | null => {
    try {
      const stored = readStored();
      if (!stored) return null;

      const draftData: DraftData<T> = JSON.parse(stored);

      // Check if draft is stale
      if (isDraftStale(draftData.metadata.savedAt)) {
        clearDraft();
        return null;
      }

      lastSavedAt.value = draftData.metadata.savedAt;
      hasDraft.value = true;
      return draftData.data;
    } catch (error) {
      console.error('Failed to load draft:', error);
      return null;
    }
  };

  /**
   * Clear draft from localStorage. A save that is still waiting for its
   * debounce goes with it, or it would write the cleared text back.
   */
  const clearDraft = () => {
    cancelScheduledSave();
    try {
      const key = storageKey();
      if (key !== null) localStorage.removeItem(key);
      hasDraft.value = false;
      lastSavedAt.value = null;
    } catch (error) {
      console.error('Failed to clear draft:', error);
    }
  };

  /**
   * Check if a draft exists
   */
  const checkForDraft = (): boolean => {
    try {
      const stored = readStored();
      if (!stored) {
        hasDraft.value = false;
        return false;
      }

      const draftData: DraftData<T> = JSON.parse(stored);

      if (isDraftStale(draftData.metadata.savedAt)) {
        clearDraft();
        return false;
      }

      lastSavedAt.value = draftData.metadata.savedAt;
      hasDraft.value = true;
      return true;
    } catch {
      hasDraft.value = false;
      return false;
    }
  };

  /**
   * Schedule auto-save with debounce
   */
  const scheduleSave = (data: T) => {
    if (!autoSaveEnabled.value) return;

    cancelScheduledSave();

    // Debounce (isSaving stays false: the localStorage write itself is instant): save after user stops making changes
    scheduled = () => {
      cancelScheduledSave();
      saveDraft(data);
    };
    debounceTimer = setTimeout(scheduled, DEBOUNCE_DELAY);
  };

  /**
   * Start periodic auto-save
   */
  const startAutoSave = (getDataFn: () => T) => {
    if (autoSaveTimer) clearInterval(autoSaveTimer);

    autoSaveTimer = setInterval(() => {
      if (autoSaveEnabled.value) {
        saveDraft(getDataFn());
      }
    }, AUTO_SAVE_DELAY);
  };

  /**
   * Stop auto-save
   */
  const stopAutoSave = () => {
    if (autoSaveTimer) {
      clearInterval(autoSaveTimer);
      autoSaveTimer = null;
    }
    cancelScheduledSave();
  };

  /**
   * Formatted last saved time
   */
  const lastSavedFormatted = computed(() => {
    if (!lastSavedAt.value) return null;
    return formatRelativeTime(lastSavedAt.value);
  });

  /**
   * Cleanup on unmount
   */
  const unregister = registerUnsavedWork(() => scheduled?.());
  onUnmounted(() => {
    unregister();
    stopAutoSave();
  });

  return {
    // State
    hasDraft,
    lastSavedAt,
    lastSavedFormatted,
    isSaving,
    autoSaveEnabled,

    // Methods
    saveDraft,
    loadDraft,
    clearDraft,
    checkForDraft,
    scheduleSave,
    startAutoSave,
    stopAutoSave,
  };
}
