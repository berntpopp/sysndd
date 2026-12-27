// composables/useOtherTabSession.ts
/**
 * Reacts when another tab ends the session or signs in as somebody else.
 *
 * `useAuth` already copies the new state into this tab, but a page that needs a
 * session would stay open: with data the user may no longer see, with unsaved text
 * that nobody keeps, or with an editor that saves under the other person's name.
 * Such a page is left here, and `useAuth` keeps the unsaved text first.
 * Public pages stay open.
 *
 * Used once, by the navbar, which is on every page.
 */

import { onMounted, onUnmounted } from 'vue';
import { useRouter } from 'vue-router';
import useToast from '@/composables/useToast';
import { useAuth } from '@/composables/useAuth';
import { flushUnsavedWork } from '@/composables/useUnsavedWork';
import { requiresSignIn } from '@/router/signInRedirect';

/** A sign-in writes its two storage keys one after the other. */
const SETTLE_MS = 500;

function userIdOf(rawUser: string | null): unknown {
  try {
    return JSON.parse(rawUser ?? 'null')?.user_id?.[0];
  } catch {
    return undefined;
  }
}

export function useOtherTabSession(): void {
  const auth = useAuth();
  const router = useRouter();
  const { makeToast } = useToast();
  let timer: ReturnType<typeof setTimeout> | undefined;
  let userBefore: unknown;

  function settle(): void {
    const before = userBefore;
    userBefore = undefined;
    auth.syncFromStorage();
    if (!requiresSignIn(router.currentRoute.value)) return;

    if (!auth.isAuthenticated.value) {
      auth.handle401();
      makeToast('Your session has ended. Sign in again to continue.', 'Signed out', 'warning');
      return;
    }
    const now = auth.user.value?.user_id?.[0];
    if (before === undefined || before === now) return;
    flushUnsavedWork();
    makeToast('Somebody else signed in in another tab.', 'User changed', 'warning');
    void router.push('/');
  }

  function onStorage({ key, oldValue }: StorageEvent): void {
    if (key !== null && key !== 'user' && key !== 'token') return;
    if (key === 'user') userBefore ??= userIdOf(oldValue);
    clearTimeout(timer);
    timer = setTimeout(settle, SETTLE_MS);
  }

  onMounted(() => window.addEventListener('storage', onStorage));
  onUnmounted(() => {
    window.removeEventListener('storage', onStorage);
    clearTimeout(timer);
  });
}

export default useOtherTabSession;
