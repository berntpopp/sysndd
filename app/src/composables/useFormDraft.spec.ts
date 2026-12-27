import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { endSessionInOtherTab } from '@/test-utils/otherTab';
import { primeAuth } from '@/test-utils/primeAuth';
import { useAuth, type UserPayload } from './useAuth';
import useFormDraft from './useFormDraft';

describe('useFormDraft scheduleSave', () => {
  beforeEach(() => {
    vi.useFakeTimers();
    localStorage.clear();
    primeAuth();
  });
  afterEach(() => {
    useAuth().logout();
    vi.useRealTimers();
  });

  // CUR-20: "Saving..." showed for the whole 2 s debounce after every keystroke.
  it('does not report saving while it only waits for the debounce', () => {
    const draft = useFormDraft<{ a: number }>('spec-form');
    draft.scheduleSave({ a: 1 });
    expect(draft.isSaving.value).toBe(false);
    expect(draft.hasDraft.value).toBe(false);

    vi.advanceTimersByTime(2000);
    expect(draft.hasDraft.value).toBe(true);
    expect(draft.isSaving.value).toBe(false);
  });

  it('a cleared draft is not written back by a save that was still waiting', () => {
    const draft = useFormDraft<{ a: number }>('spec-form');
    draft.scheduleSave({ a: 1 });
    draft.clearDraft();
    vi.advanceTimersByTime(5000);

    expect(draft.checkForDraft()).toBe(false);
  });

  it.each(['handle401', 'logout'] as const)(
    'stores a change that still waits for its debounce when the session ends (%s)',
    (end) => {
      const draft = useFormDraft<{ a: number }>('spec-form');
      draft.scheduleSave({ a: 7 });
      useAuth()[end]();
      expect(useAuth().user.value).toBeNull();

      primeAuth();
      expect(useFormDraft<{ a: number }>('spec-form').loadDraft()).toEqual({ a: 7 });
    }
  );

  it.each([
    ['ended', () => endSessionInOtherTab()],
    [
      'replaced',
      () => {
        const { user } = primeAuth();
        primeAuth('other-token', { ...user, user_id: [2] } as UserPayload);
      },
    ],
  ])('stays with its author when another tab %s the session', (_how, change) => {
    const { user } = primeAuth();
    const draft = useFormDraft<{ a: number }>('spec-form');
    change();
    draft.scheduleSave({ a: 3 });
    vi.advanceTimersByTime(2000);

    primeAuth('other-token', { ...user, user_id: [2] } as UserPayload);
    expect(useFormDraft<{ a: number }>('spec-form').loadDraft()).toBeNull();
    primeAuth('test-token', user);
    expect(useFormDraft<{ a: number }>('spec-form').loadDraft()).toEqual({ a: 3 });
  });

  it('is offered to the user who wrote it and to nobody else', () => {
    const { user } = primeAuth();
    useFormDraft<{ a: number }>('spec-form').saveDraft({ a: 1 });

    primeAuth('other-token', { ...user, user_id: [2] } as UserPayload);
    const other = useFormDraft<{ a: number }>('spec-form');
    expect(other.checkForDraft()).toBe(false);
    expect(other.loadDraft()).toBeNull();

    primeAuth('test-token', user);
    expect(useFormDraft<{ a: number }>('spec-form').loadDraft()).toEqual({ a: 1 });
  });

  it('stores nothing without a signed-in user and drops drafts without an owner', () => {
    localStorage.setItem('sysndd_draft_create-entity', '{"metadata":{},"data":{}}');
    useAuth().logout();
    vi.mocked(localStorage.setItem).mockClear();
    const draft = useFormDraft<{ a: number }>('create-entity');

    expect(draft.saveDraft({ a: 1 })).toBe(false);
    expect(localStorage.setItem).not.toHaveBeenCalled();
    expect(localStorage.getItem('sysndd_draft_create-entity')).toBeNull();
  });
});
