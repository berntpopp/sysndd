// composables/useCmsContent.ts
/**
 * Composable for CMS content API integration.
 * Handles draft save/load and publish workflow.
 */
import { ref, computed } from 'vue';
import type { AboutSection } from '@/types';
import {
  getAboutDraft,
  getPublishedAboutVersion,
  publishAbout,
  saveAboutDraft,
  type VersionedAboutSections,
} from '@/api/about';
import { isApiError, unwrapScalar } from '@/api/client';
import { extractApiErrorMessage } from '@/utils/api-errors';

/**
 * Composable for About page CMS content management.
 */
export function useCmsContent() {
  const sections = ref<AboutSection[]>([]);
  const isLoading = ref(false);
  const isSaving = ref(false);
  const isPublishing = ref(false);
  const error = ref<string | null>(null);
  const lastSavedAt = ref<Date | null>(null);
  const currentVersion = ref<number | null>(null);
  const isDraft = ref(false);
  const apiAvailable = ref(true);

  /** Published version the edited text started from. */
  const baseVersion = ref<number | null>(null);
  /** Why a publish was refused, when a newer version than `baseVersion` exists. */
  const versionConflict = ref<string | null>(null);
  /** The text the server holds for this user, to tell edits from a mere visit. */
  const savedText = ref('[]');

  const hasUnsavedChanges = computed(() => JSON.stringify(sections.value) !== savedText.value);

  // Writes run one after the other. A draft save that overtook a publish would
  // bring back the draft the publish removed.
  let lastWrite: Promise<unknown> = Promise.resolve();
  function afterLastWrite<T>(write: () => Promise<T>): Promise<T> {
    const result = lastWrite.then(write);
    lastWrite = result.catch(() => {});
    return result;
  }

  function showContent(content: VersionedAboutSections): void {
    sections.value = content.sections;
    baseVersion.value = content.baseVersion;
    versionConflict.value = null;
  }

  /**
   * Load draft or published content for editing.
   * Returns true if API is available, false if not.
   */
  async function loadDraft(): Promise<boolean> {
    isLoading.value = true;
    error.value = null;

    try {
      const draft = await getAboutDraft({
        timeout: 5000,
        withCredentials: true,
      });

      showContent(draft);
      savedText.value = JSON.stringify(draft.sections);
      isDraft.value = true;
      lastSavedAt.value = null;
      apiAvailable.value = true;
      return true;
    } catch (err: unknown) {
      // Handle 404 gracefully - API not configured yet
      const axiosError = err as { response?: { status?: number } };
      if (axiosError.response?.status === 404) {
        apiAvailable.value = false;
        sections.value = [];
        isDraft.value = true;
        // Don't set error for 404 - it's expected when API isn't set up
        return false;
      }
      error.value = err instanceof Error ? err.message : 'Failed to load content';
      apiAvailable.value = false;
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  function writeDraft(): Promise<boolean> {
    return afterLastWrite(async () => {
      const edited = sections.value;
      if (edited.length === 0) {
        error.value = 'Cannot save empty content';
        return false;
      }

      error.value = null;

      try {
        await saveAboutDraft(edited, baseVersion.value, { withCredentials: true });

        savedText.value = JSON.stringify(edited);
        lastSavedAt.value = new Date();
        isDraft.value = true;
        return true;
      } catch (err) {
        error.value = extractApiErrorMessage(err, 'Failed to save draft');
        return false;
      }
    });
  }

  /**
   * Save current sections as draft.
   */
  async function saveDraft(): Promise<boolean> {
    if (isSaving.value) return false;
    isSaving.value = true;
    try {
      return await writeDraft();
    } finally {
      isSaving.value = false;
    }
  }

  /**
   * Save the draft if it was edited. Without edits there is nothing to keep, and
   * a stored draft would hide versions that are published later.
   *
   * It does not set `isSaving`: clicking Save Draft or Publish blurs the editor,
   * and a button that this autosave disables swallows the click it belongs to.
   * The writes still run in order.
   */
  async function saveDraftIfEdited(): Promise<void> {
    await lastWrite;
    if (hasUnsavedChanges.value && sections.value.length > 0) await writeDraft();
  }

  /**
   * Publish current sections (creates new version).
   */
  async function publish(): Promise<boolean> {
    if (sections.value.length === 0) {
      error.value = 'Cannot publish empty content';
      return false;
    }
    if (isPublishing.value) return false;

    isPublishing.value = true;
    error.value = null;

    return afterLastWrite(async () => {
      const edited = sections.value;
      try {
        const response = await publishAbout(edited, baseVersion.value, { withCredentials: true });

        currentVersion.value = unwrapScalar(response.version) ?? null;
        baseVersion.value = currentVersion.value ?? baseVersion.value;
        savedText.value = JSON.stringify(edited);
        versionConflict.value = null;
        lastSavedAt.value = new Date();
        isDraft.value = false;
        return true;
      } catch (err) {
        const message = extractApiErrorMessage(err, 'Failed to publish');
        if (isApiError(err) && err.response?.status === 409) versionConflict.value = message;
        else error.value = message;
        return false;
      } finally {
        isPublishing.value = false;
      }
    });
  }

  /**
   * Replace the edited text with the published version. The stored draft is
   * unchanged until the next save.
   */
  async function loadPublished(): Promise<boolean> {
    isLoading.value = true;
    error.value = null;

    try {
      showContent(await getPublishedAboutVersion({ withCredentials: true }));
      return true;
    } catch (err) {
      error.value = extractApiErrorMessage(err, 'Failed to load the published version');
      return false;
    } finally {
      isLoading.value = false;
    }
  }

  /**
   * Add a new section.
   */
  function addSection(section: Omit<AboutSection, 'sort_order'>): void {
    const newSection: AboutSection = {
      ...section,
      sort_order: sections.value.length,
    };
    sections.value = [...sections.value, newSection];
  }

  /**
   * Update an existing section.
   */
  function updateSection(index: number, updates: Partial<AboutSection>): void {
    if (index >= 0 && index < sections.value.length) {
      const updated = [...sections.value];
      updated[index] = { ...updated[index], ...updates };
      sections.value = updated;
    }
  }

  /**
   * Remove a section.
   */
  function removeSection(index: number): void {
    if (index >= 0 && index < sections.value.length) {
      const updated = sections.value.filter((_, i) => i !== index);
      // Recalculate sort_order
      sections.value = updated.map((s, i) => ({ ...s, sort_order: i }));
    }
  }

  /**
   * Reorder sections (for drag-and-drop).
   */
  function reorderSections(newOrder: AboutSection[]): void {
    sections.value = newOrder.map((s, i) => ({ ...s, sort_order: i }));
  }

  return {
    // State
    sections,
    isLoading,
    isSaving,
    isPublishing,
    error,
    lastSavedAt,
    currentVersion,
    isDraft,
    hasUnsavedChanges,
    baseVersion,
    versionConflict,
    apiAvailable,

    // Methods
    loadDraft,
    saveDraft,
    saveDraftIfEdited,
    publish,
    loadPublished,
    addSection,
    updateSection,
    removeSection,
    reorderSections,
  };
}

export default useCmsContent;
