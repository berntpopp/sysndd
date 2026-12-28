// views/curate/composables/useEditorDraft.ts
/**
 * Keeps the unsaved text of a review or status editor when the session ends,
 * and offers it back the next time the same user edits the same entity.
 *
 * - The text is stored per user and entity, under the user who opened the
 *   editor, and only while the editor holds unsaved changes.
 * - It is never put back without a click. The offer says when the record on the
 *   server is no longer the one the text was written on.
 * - It is removed by a successful save, by Discard, or after 7 days
 *   (`useFormDraft`).
 *
 * The re-review, approval and "Modify an entity" editors share the same fields,
 * so a text started in one of them is offered in the others too.
 */

import { onUnmounted, reactive, ref, watch, type Ref } from 'vue';
import { useAuth } from '@/composables/useAuth';
import useFormDraft, { formatRelativeTime } from '@/composables/useFormDraft';
import { registerUnsavedWork } from '@/composables/useUnsavedWork';
import type { EditSession } from './useEditSession';

export interface ReviewDraftFields {
  synopsis: string;
  comment: string;
  phenotypes: string[];
  variationOntology: string[];
  /** Machine-derived terms the curator confirmed since opening the editor. */
  variationConfirmed: string[];
  publications: string[];
  genereviews: string[];
}

export interface StatusDraftFields {
  category_id: number | null;
  comment: string;
  problematic: boolean;
}

interface StoredDraft<Fields> {
  /** The review or status row that was edited, and its fields as loaded. */
  recordId: unknown;
  base: Fields;
  fields: Fields;
  /** Text kept earlier that nobody had restored or discarded yet. */
  older?: KeptDraft<Fields>;
}

interface KeptDraft<Fields> {
  savedAt: number;
  draft: StoredDraft<Fields>;
}

export interface DraftOffer {
  /** For display, e.g. "5 mins ago". */
  savedAt: string;
  /** The record on the server is not the one the text was written on. */
  changed: boolean;
}

/** What `DraftRestoreNotice` shows and calls. */
export interface EditorDraft {
  offer: DraftOffer | null;
  restore: () => void;
  discard: () => void;
}

export type DraftToast = (
  message: string,
  title?: string,
  variant?: 'warning',
  autoHide?: boolean
) => void;

export interface UseEditorDraftOptions<Fields> {
  kind: 'review' | 'status';
  session: Pick<EditSession<unknown>, 'phase' | 'target' | 'onSaved'>;
  /** What is being edited, or null while the session edits something else. */
  record: () => { entityId: unknown; recordId: unknown } | null;
  read: () => Fields;
  write: (fields: Fields, context?: { changed: boolean }) => void;
  isDirty: () => boolean;
  makeToast: DraftToast;
}

const KEPT_MESSAGE =
  'Your session ended while you were editing. Your unsaved changes are kept in this browser ' +
  'for 7 days. Sign in again and open the same entity to get them back.';
const LOST_MESSAGE =
  'Your session ended while you were editing, and your unsaved changes could not be kept: ' +
  'the storage of this browser is full or blocked.';

/** Order-independent comparison: the API does not promise an order for lists. */
function sameFields(a: object, b: object): boolean {
  const canonical = (fields: object) =>
    JSON.stringify(
      Object.entries(fields)
        .map(([key, value]) => [key, Array.isArray(value) ? [...value].sort() : value])
        .sort()
    );
  return canonical(a) === canonical(b);
}

export function useEditorDraft<Fields extends object>(
  options: UseEditorDraftOptions<Fields>
): EditorDraft {
  const { kind, session, record, read, write, isDirty, makeToast } = options;
  const { user } = useAuth();

  /** Who opened the editor. Another tab can end the session while it is loading. */
  let openedBy: number | undefined;
  /** The open record. Fixed on opening, so a later sign-in cannot take it over. */
  let opened: { ownerId: number; key: string; recordId: unknown; base: Fields } | null = null;
  const stored = useFormDraft<StoredDraft<Fields>>(() => opened?.key ?? '', {
    ownerId: () => opened?.ownerId,
  });
  const offer: Ref<DraftOffer | null> = ref(null);
  let offered: KeptDraft<Fields> | null = null;
  /** A kept text that is in the form again, but not saved yet. */
  let restored: KeptDraft<Fields> | null = null;

  function show(kept: KeptDraft<Fields> | null | undefined): void {
    offered = kept ?? null;
    offer.value =
      kept && opened
        ? {
            savedAt: formatRelativeTime(kept.savedAt),
            changed:
              kept.draft.recordId !== opened.recordId || !sameFields(kept.draft.base, opened.base),
          }
        : null;
  }

  function lookForDraft(): void {
    show(null);
    restored = null;
    opened = null;
    const userId = user.value?.user_id?.[0];
    if (session.phase.value !== 'ready') {
      openedBy = userId;
      return;
    }
    const ownerId = userId ?? openedBy;
    const current = record();
    if (ownerId === undefined || !current?.entityId) return;
    opened = {
      ownerId,
      key: `${kind}-entity-${current.entityId}`,
      recordId: current.recordId,
      base: read(),
    };

    const draft = stored.loadDraft();
    if (!draft) return;
    let kept: KeptDraft<Fields> | undefined = {
      savedAt: stored.lastSavedAt.value ?? Date.now(),
      draft,
    };
    // Skip a text whose save had reached the server after all.
    while (kept && sameFields(kept.draft.fields, opened.base)) kept = kept.draft.older;
    if (kept?.draft !== draft) keep(kept);
    show(kept);
  }

  /** Stores what is left after a part of the kept texts is gone. */
  function keep(kept: KeptDraft<Fields> | undefined): void {
    if (kept) stored.saveDraft(kept.draft, kept.savedAt);
    else stored.clearDraft();
  }

  function restore(): void {
    if (!offered) return;
    write(offered.draft.fields, { changed: Boolean(offer.value?.changed) });
    // Stays stored until it is saved or discarded.
    restored = offered;
    show(offered.draft.older);
  }

  function discard(): void {
    const older = offered?.draft.older;
    if (restored) {
      restored = { ...restored, draft: { ...restored.draft, older } };
      keep(restored);
    } else {
      keep(older);
    }
    show(older);
  }

  function keepUnsaved(): void {
    if (!opened || session.phase.value !== 'ready' || !isDirty()) return;
    const { recordId, base } = opened;
    const isKept = stored.saveDraft({
      recordId,
      base,
      fields: read(),
      ...(offered && { older: offered }),
    });
    tellOnce(makeToast, isKept);
  }

  watch([session.phase, session.target], lookForDraft);
  session.onSaved(() => {
    if (opened) keep(offered ?? undefined);
  });
  onUnmounted(registerUnsavedWork(keepUnsaved));

  return reactive({ offer, restore, discard });
}

let toldJustNow = false;
/** One message, also when a review and a status are kept together. */
function tellOnce(makeToast: DraftToast, isKept: boolean): void {
  if (toldJustNow) return;
  toldJustNow = true;
  queueMicrotask(() => {
    toldJustNow = false;
  });
  if (isKept) makeToast(KEPT_MESSAGE, 'Unsaved changes kept', 'warning', false);
  else makeToast(LOST_MESSAGE, 'Unsaved changes lost', 'warning', false);
}

export default useEditorDraft;
