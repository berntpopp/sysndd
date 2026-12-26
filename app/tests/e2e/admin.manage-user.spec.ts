// app/tests/e2e/admin.manage-user.spec.ts
import type { Page } from '@playwright/test';
import { test, expect } from './fixtures/auth';
import { clickAndAwaitWrite, openModal, readRows, reseedUsers } from './fixtures/curation';
import { testUsers } from './fixtures/test-users';

async function openPage(page: Page): Promise<void> {
  await page.goto('/ManageUser');
  await expect(page.getByRole('heading', { name: /Manage Users/i })).toBeVisible({
    timeout: 10_000,
  });
  await expect(page.getByText(testUsers.user.username).first()).toBeVisible({ timeout: 10_000 });
}

test.describe('admin: manage user', () => {
  test.afterEach(() => reseedUsers());

  test('admin can open the Manage Users page and see the search input', async ({ loggedInAs }) => {
    const page = await loggedInAs('admin');
    await openPage(page);
    await expect(
      page.getByPlaceholder(/Search by name, email, institution/i).first()
    ).toBeVisible();
  });

  test('an edit is saved for the opened user and typed passwords do not carry over', async ({
    loggedInAs,
    request,
  }) => {
    const page = await loggedInAs('admin');
    await openPage(page);
    await page.getByRole('button', { name: `Edit user ${testUsers.reviewer.username}` }).click();
    const password = openModal(page).locator('input[type="password"]').first();
    await password.fill('Meant-For-Reviewer1!');
    await openModal(page).getByRole('button', { name: 'Cancel' }).click();
    await expect(openModal(page)).toHaveCount(0);

    await page.getByRole('button', { name: `Edit user ${testUsers.user.username}` }).click();
    await expect(password).toHaveValue('');
    const comment = openModal(page).locator('textarea').first();
    await comment.fill('Edited by the end-to-end test');
    const save = openModal(page).locator('.modal-footer .btn-primary');
    const saved = await clickAndAwaitWrite(page, save, /^\/api\/user\/update$/);
    expect(saved.status(), await saved.text()).toBeLessThan(400);
    await expect(openModal(page)).toHaveCount(0, { timeout: 10_000 });

    const users = await readRows(request, '/api/user/table?page_size=all', 'admin');
    const commentOf = (name: string) => users.find((row) => row.user_name === name)?.comment;
    expect(commentOf(testUsers.user.username)).toBe('Edited by the end-to-end test');
    expect(commentOf(testUsers.reviewer.username)).not.toBe('Edited by the end-to-end test');
  });

  test('a bulk dialog names the users selected before the list was filtered', async ({
    loggedInAs,
  }) => {
    const page = await loggedInAs('admin');
    await openPage(page);
    const select = (name: string) => page.getByRole('checkbox', { name: `Select user ${name}` });
    await select(testUsers.user.username).check();
    await page.getByLabel('Search users').fill(testUsers.reviewer.username);
    await expect(select(testUsers.user.username)).toHaveCount(0, { timeout: 10_000 });
    await select(testUsers.reviewer.username).check();

    // The icon glyph is part of the accessible name; "Delete user ..." is a row button.
    await page.getByRole('button', { name: /^\W*Delete$/ }).click();
    await expect(openModal(page)).toContainText(testUsers.user.username);
    await expect(openModal(page)).toContainText(testUsers.reviewer.username);
    await openModal(page).getByRole('button', { name: 'Cancel' }).click();
  });
});
