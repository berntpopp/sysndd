// views/curate/composables/__tests__/useEditorDraft.spec.ts
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { flushPromises, mount } from '@vue/test-utils';
import { defineComponent, ref } from 'vue';
import { primeAuth } from '@/test-utils/primeAuth';
import { useAuth } from '@/composables/useAuth';
import router from '@/router';
import { markAuthGuard } from '@/router/signInRedirect';
import { endSessionInOtherTab } from '@/test-utils/otherTab';
import { reviewRefsDraftSource, statusInfoDraftSource } from '../editorDraftSources';
import { useEditorDraft } from '../useEditorDraft';
import { useEditSession } from '../useEditSession';

vi.mock('@/router', () => ({
  default: { push: vi.fn(), currentRoute: { value: { path: '/x', fullPath: '/x' } } },
}));

interface Row {
  status_id: number;
  entity_id: number;
  category_id: number;
  comment: string;
  problematic: boolean;
}
const row = (over: Partial<Row> = {}): Row => ({
  status_id: 201,
  entity_id: 501,
  category_id: 1,
  comment: 'as saved',
  problematic: false,
  ...over,
});

const signIn = (userId: number) => {
  const { user } = primeAuth();
  primeAuth(`token-${userId}`, { ...user, user_id: [userId] });
};

const storedDrafts = () =>
  Array.from({ length: localStorage.length }, (_, i) => localStorage.key(i)!).filter((key) =>
    key.startsWith('sysndd_draft_')
  );

/** One mounted editor over a status row. */
function editor() {
  const makeToast = vi.fn();
  const info = ref<Row>(row());
  const dirty = ref(false);
  const session = useEditSession<number>();
  let draft!: ReturnType<typeof useEditorDraft>;
  const wrapper = mount(
    defineComponent({
      setup() {
        draft = useEditorDraft({
          ...statusInfoDraftSource(info, dirty),
          session,
          record: () => ({ entityId: info.value.entity_id, recordId: info.value.status_id }),
          makeToast,
        });
        return () => null;
      },
    })
  );
  const open = async (loaded = row()) => {
    session.close();
    dirty.value = false;
    await session.open(loaded.status_id, async () => {
      info.value = loaded;
    });
    await flushPromises();
  };
  const type = (comment: string) => {
    info.value = { ...info.value, comment };
    dirty.value = true;
  };
  return { makeToast, info, session, draft, open, type, close: () => wrapper.unmount() };
}

/** Types into the editor of one user and lets the session expire. */
async function loseSession(comment = 'an hour of work') {
  const first = editor();
  await first.open();
  first.type(comment);
  useAuth().handle401();
  first.close();
  return first;
}

/** Puts the user on a page that needs a session. */
function openProtectedPage(): void {
  const guard = () => true;
  markAuthGuard(guard);
  Object.assign(router.currentRoute.value, { matched: [{ beforeEnter: guard }] });
}

describe('useEditorDraft', () => {
  beforeEach(() => signIn(1));
  afterEach(() => {
    useAuth().logout();
    localStorage.clear();
  });

  it('offers the text of an expired session back to the same user', async () => {
    const { makeToast } = await loseSession();
    expect(makeToast).toHaveBeenCalledTimes(1);
    expect(makeToast.mock.calls[0]).toEqual([
      expect.stringContaining('kept in this browser'),
      expect.any(String),
      'warning',
      false,
    ]);

    signIn(1);
    const next = editor();
    await next.open();
    expect(next.draft.offer).toMatchObject({ changed: false });
    // Offered, not applied.
    expect(next.info.value.comment).toBe('as saved');
    next.draft.restore();
    expect(next.info.value.comment).toBe('an hour of work');
    expect(next.draft.offer).toBeNull();
    next.close();
  });

  it('also keeps the text on a sign-out', async () => {
    const first = editor();
    await first.open();
    first.type('typed');
    useAuth().logout();
    first.close();

    signIn(1);
    const next = editor();
    await next.open();
    expect(next.draft.offer).not.toBeNull();
    next.close();
  });

  it.each(['open', 'loading'] as const)(
    'keeps the text when another tab ended the session while the editor was %s',
    async (moment) => {
      openProtectedPage();
      vi.mocked(router.push).mockClear();
      const first = editor();
      if (moment === 'loading') {
        await first.session.open(201, async () => {
          await flushPromises();
          endSessionInOtherTab();
        });
        await flushPromises();
      } else {
        await first.open();
        endSessionInOtherTab();
      }
      first.type('an hour of work');
      expect(useAuth().user.value).toBeNull();
      // The next save answers 401.
      expect(useAuth().handle401()).toBe(true);
      expect(router.push).toHaveBeenCalledTimes(1);
      first.close();
      expect(storedDrafts()).toEqual(['sysndd_draft_user-1_status-entity-501']);

      signIn(2);
      const other = editor();
      await other.open();
      expect(other.draft.offer).toBeNull();
      other.close();

      signIn(1);
      const next = editor();
      await next.open();
      next.draft.restore();
      expect(next.info.value.comment).toBe('an hour of work');
      next.close();
    }
  );

  it('keeps the text for its author when another user signed in in another tab', async () => {
    const first = editor();
    await first.open();
    first.type('written by user 1');
    signIn(2);
    useAuth().handle401();
    first.close();
    expect(storedDrafts()).toEqual(['sysndd_draft_user-1_status-entity-501']);
  });

  it('never offers it to another user or for another entity', async () => {
    await loseSession();
    signIn(2);
    const other = editor();
    await other.open();
    expect(other.draft.offer).toBeNull();
    other.close();

    signIn(1);
    const next = editor();
    await next.open(row({ entity_id: 502 }));
    expect(next.draft.offer).toBeNull();
    next.close();
  });

  it('stores the text for the user who typed it, not for a later one', async () => {
    const first = editor();
    await first.open();
    first.type('typed by user 1');
    signIn(2);
    useAuth().handle401();
    first.close();

    signIn(2);
    const second = editor();
    await second.open();
    expect(second.draft.offer).toBeNull();
    second.close();
    signIn(1);
    const owner = editor();
    await owner.open();
    expect(owner.draft.offer).not.toBeNull();
    owner.close();
  });

  it.each([
    ['its fields', row({ category_id: 3 })],
    ['the row', row({ status_id: 240 })],
  ])('says so when %s changed on the server meanwhile', async (_what, loaded) => {
    await loseSession();
    signIn(1);
    const next = editor();
    await next.open(loaded);
    expect(next.draft.offer).toMatchObject({ changed: true });
    expect(next.info.value.category_id).toBe(loaded.category_id);
    next.close();
  });

  it('stores nothing without unsaved changes or with the editor closed', async () => {
    const first = editor();
    await first.open();
    useAuth().handle401();
    signIn(1);
    first.type('given up');
    first.session.close();
    useAuth().handle401();

    expect(first.makeToast).not.toHaveBeenCalled();
    expect(storedDrafts()).toEqual([]);
    first.close();
  });

  it('forgets the text after a save and after Discard', async () => {
    for (const settle of ['save', 'discard'] as const) {
      await loseSession();
      signIn(1);
      const next = editor();
      await next.open();
      if (settle === 'discard') {
        next.draft.discard();
      } else {
        next.draft.restore();
        await next.session.save(async () => undefined);
      }
      await next.open();
      expect(next.draft.offer).toBeNull();
      next.close();
    }
  });

  it('keeps the restored text until it is saved', async () => {
    await loseSession();
    signIn(1);
    const next = editor();
    await next.open();
    next.draft.restore();
    await expect(
      next.session.save(async () => {
        throw new Error('500');
      })
    ).rejects.toThrow();
    await next.open();
    expect(next.draft.offer).not.toBeNull();
    next.close();
  });

  it('does not offer text that had reached the server after all', async () => {
    await loseSession('saved after all');
    signIn(1);
    const next = editor();
    await next.open(row({ comment: 'saved after all' }));
    expect(next.draft.offer).toBeNull();
    next.close();
  });

  describe('with an earlier text that nobody answered', () => {
    /** The session ends twice; the first text was offered but not answered. */
    async function loseTwice() {
      await loseSession('first text');
      signIn(1);
      await loseSession('second text');
      signIn(1);
      const next = editor();
      await next.open();
      return next;
    }

    it('offers both, the newest first', async () => {
      const next = await loseTwice();
      next.draft.restore();
      expect(next.info.value.comment).toBe('second text');
      expect(next.draft.offer).not.toBeNull();
      next.draft.restore();
      expect(next.info.value.comment).toBe('first text');
      expect(next.draft.offer).toBeNull();
      next.close();
    });

    it('discards one at a time', async () => {
      const next = await loseTwice();
      next.draft.discard();
      await next.open();
      expect(next.draft.offer).not.toBeNull();
      next.draft.restore();
      expect(next.info.value.comment).toBe('first text');
      next.close();
    });

    it('drops the earlier one without the one in the form', async () => {
      const next = await loseTwice();
      next.draft.restore();
      next.draft.discard();
      expect(next.info.value.comment).toBe('second text');
      await next.open();
      next.draft.restore();
      expect(next.info.value.comment).toBe('second text');
      expect(next.draft.offer).toBeNull();
      next.close();
    });

    it('still offers it after the other one was saved', async () => {
      const next = await loseTwice();
      next.draft.restore();
      await next.session.save(async () => undefined);
      await next.open(row({ comment: 'second text' }));
      expect(next.draft.offer).not.toBeNull();
      next.draft.restore();
      expect(next.info.value.comment).toBe('first text');
      next.close();
    });
  });

  it('says so when the browser cannot store the text', async () => {
    const setItem = vi.spyOn(window.localStorage, 'setItem').mockImplementation(() => {
      throw new DOMException('full', 'QuotaExceededError');
    });
    const log = vi.spyOn(console, 'error').mockImplementation(() => undefined);
    const { makeToast } = await loseSession();
    setItem.mockRestore();
    log.mockRestore();
    expect(makeToast).toHaveBeenCalledTimes(1);
    expect(makeToast.mock.calls[0][0]).toContain('could not be kept');
  });

  it('removes text older than seven days', async () => {
    await loseSession();
    const [key] = storedDrafts();
    const stored = JSON.parse(localStorage.getItem(key)!);
    stored.metadata.savedAt -= 8 * 24 * 60 * 60 * 1000;
    localStorage.setItem(key, JSON.stringify(stored));

    // Whoever opens a form next, not only its owner.
    signIn(2);
    editor().close();
    expect(localStorage.getItem(key)).toBeNull();
  });

  it('clones review draft arrays on restore and clears variationConfirmed when server record changed', async () => {
    function reviewEditor() {
      const makeToast = vi.fn();
      const info = ref({ review_id: 10, entity_id: 77, synopsis: 'initial', comment: '' });
      const phenotypes = ref<string[]>(['1-HP:0001249']);
      const variationOntology = ref<string[]>(['1-VariO:0017']);
      const variationConfirmed = ref<string[]>([]);
      const publications = ref<string[]>(['PMID:123456']);
      const genereviews = ref<string[]>([]);
      const dirty = ref(false);
      const session = useEditSession<number>();
      let draft!: ReturnType<typeof useEditorDraft>;
      const wrapper = mount(
        defineComponent({
          setup() {
            draft = useEditorDraft({
              ...reviewRefsDraftSource({
                info,
                phenotypes,
                variationOntology,
                variationConfirmed,
                publications,
                genereviews,
              }),
              isDirty: () => dirty.value,
              session,
              record: () => ({ entityId: info.value.entity_id, recordId: info.value.review_id }),
              makeToast,
            });
            return () => null;
          },
        })
      );
      const open = async (over: Partial<typeof info.value> = {}) => {
        session.close();
        dirty.value = false;
        await session.open(over.review_id ?? 10, async () => {
          info.value = { review_id: 10, entity_id: 77, synopsis: 'initial', comment: '', ...over };
          phenotypes.value = ['1-HP:0001249'];
          variationOntology.value = ['1-VariO:0017'];
          variationConfirmed.value = [];
          publications.value = ['PMID:123456'];
          genereviews.value = [];
        });
        await flushPromises();
      };
      return {
        info,
        phenotypes,
        variationOntology,
        variationConfirmed,
        publications,
        dirty,
        draft,
        open,
        close: () => wrapper.unmount(),
      };
    }

    // Session 1: edit phenotypes and confirm a machine-derived variation term, then lose session.
    const first = reviewEditor();
    await first.open();
    first.phenotypes.value = ['1-HP:0001249', '1-HP:0001250'];
    first.variationConfirmed.value = ['1-VariO:0017'];
    first.dirty.value = true;
    useAuth().handle401();
    first.close();

    // Unchanged record: restore keeps variationConfirmed AND isolates array references.
    signIn(1);
    const same = reviewEditor();
    await same.open();
    expect(same.draft.offer).toMatchObject({ changed: false });
    same.draft.restore();
    expect(same.variationConfirmed.value).toEqual(['1-VariO:0017']);
    // Mutating restored array in place must not mutate what discard() re-saves.
    same.phenotypes.value.push('1-HP:9999999');
    same.draft.discard();
    same.close();

    // Verify stored draft still has the original 2 phenotypes (not the in-place push).
    const check = reviewEditor();
    await check.open();
    check.draft.restore();
    expect(check.phenotypes.value).toEqual(['1-HP:0001249', '1-HP:0001250']);
    check.close();

    // Changed server record (#608): restore must NOT re-arm variationConfirmed.
    const changed = reviewEditor();
    await changed.open({ review_id: 11, synopsis: 'updated on server' });
    expect(changed.draft.offer).toMatchObject({ changed: true });
    changed.draft.restore();
    expect(changed.variationConfirmed.value).toEqual([]);
    expect(changed.phenotypes.value).toEqual(['1-HP:0001249', '1-HP:0001250']);
    changed.close();
  });
});
