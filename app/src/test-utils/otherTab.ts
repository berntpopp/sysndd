// test-utils/otherTab.ts

/** What this tab sees when the user signs out in another tab of the browser. */
export function endSessionInOtherTab(): void {
  for (const key of ['token', 'user']) {
    const oldValue = localStorage.getItem(key);
    localStorage.removeItem(key);
    window.dispatchEvent(new StorageEvent('storage', { key, oldValue }));
  }
}

/** What this tab sees when somebody signs in in another tab. */
export function signInInOtherTab(token: string, user: object): void {
  for (const [key, newValue] of [
    ['token', token],
    ['user', JSON.stringify(user)],
  ]) {
    const oldValue = localStorage.getItem(key);
    localStorage.setItem(key, newValue);
    window.dispatchEvent(new StorageEvent('storage', { key, oldValue, newValue }));
  }
}
