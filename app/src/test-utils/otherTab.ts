// test-utils/otherTab.ts

/** What this tab sees when the user signs out in another tab of the browser. */
export function endSessionInOtherTab(): void {
  for (const key of ['token', 'user']) {
    localStorage.removeItem(key);
    window.dispatchEvent(new StorageEvent('storage', { key }));
  }
}
