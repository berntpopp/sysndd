// app/tests/e2e/auth.password-reset.spec.ts
import { test, expect } from './fixtures/auth';

/** The page reads only `exp` from the link token; the server checks the signature. */
function unsignedToken(): string {
  const part = (value: unknown) => Buffer.from(JSON.stringify(value)).toString('base64url');
  const exp = Math.floor(Date.now() / 1000) + 3600;
  return `${part({ alg: 'HS256', typ: 'JWT' })}.${part({ exp })}.bm90LXZhbGlk`;
}

test.describe('auth: password reset flow', () => {
  test('a failed link request keeps the address, a sent one is confirmed', async ({ page }) => {
    let status = 500;
    await page.route('**/api/user/password/reset/request', (route) =>
      route.fulfill({
        status,
        contentType: 'application/json',
        body: JSON.stringify(status === 500 ? { error: 'Mail server down' } : { message: 'ok' }),
      })
    );
    await page.goto('/PasswordReset');
    const email = page.locator('#reset-email');
    await email.fill('name@example.test');
    const send = page.getByRole('button', { name: 'Send reset link' });
    await send.click();
    await expect(page.getByText('Mail server down')).toBeVisible();
    await page.waitForTimeout(1500); // the redirect of a sent request comes after 1 s
    await expect(email).toHaveValue('name@example.test');

    status = 200;
    await send.click();
    await expect(page.getByText(/your request has been sent/i)).toBeVisible();
    await expect(page).toHaveURL(/\/$/, { timeout: 10_000 });
  });

  test('a link the server refuses changes nothing and reports no success', async ({ page }) => {
    await page.goto(`/PasswordReset/${unsignedToken()}`);
    await page.locator('#reset-new-password').fill('NewPassw0rd!');
    await page.locator('#reset-repeat-password').fill('NewPassw0rd!');
    const answer = page.waitForResponse(/\/api\/user\/password\/reset\/change/);
    await page.getByRole('button', { name: 'Change password' }).click();
    expect((await answer).status()).toBeGreaterThanOrEqual(400);
    await expect(page.getByText(/Your password was changed/)).toHaveCount(0);
  });

  test('reset request → reset change → new password works', async () => {
    // The API only mails the link, so the token is not available here. Reading
    // it from Mailpit needs a mail lane in this stack.
    test.skip(true, 'reset-token retrieval mechanism not yet wired into the Playwright stack');
  });
});
