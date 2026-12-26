// app/tests/e2e/review.approve.spec.ts
import type { Page } from '@playwright/test';
import { test, expect } from './fixtures/auth';
import {
  APPROVED_REVIEW_ID,
  APPROVED_STATUS_ID,
  ENTITY_ID,
  clickAndAwaitWrite,
  failNextWrite,
  openModal,
  publicState,
  readRows,
  reseedBaseline,
  savedId,
} from './fixtures/curation';

async function openQueue(page: Page): Promise<void> {
  await page.goto('/Review');
  await expect(page.getByRole('heading', { name: /Re-review table/i })).toBeVisible({
    timeout: 20_000,
  });
}

const rowButton = (page: Page, action: string) =>
  page.getByRole('button', { name: `${action} for sysndd:${ENTITY_ID}` });

test.describe('review: re-review queue', () => {
  test.beforeEach(() => reseedBaseline());
  test.afterEach(() => reseedBaseline());

  test('reviewer can open the Review queue and see the page header', async ({ loggedInAs }) => {
    await openQueue(await loggedInAs('reviewer'));
  });

  test('an edit stays a draft, and approving the review leaves the status pending', async ({
    loggedInAs,
    request,
  }) => {
    const before = await publicState(request);
    const synopsis = 'Synopsis written by the re-review end-to-end test.';
    const page = await loggedInAs('curator');
    await openQueue(page);

    // Edit the approved review. The live review must not change.
    await rowButton(page, 'Edit review').click();
    const field = openModal(page).locator('#review-textarea-synopsis');
    await expect(field).toHaveValue(String(before.synopsis), { timeout: 20_000 });
    await field.fill(synopsis);
    const savedReview = await clickAndAwaitWrite(
      page,
      openModal(page).getByRole('button', { name: /Save Review/i }),
      /^\/api\/review\/update$/
    );
    expect(savedReview.status(), await savedReview.text()).toBeLessThan(400);
    const reviewId = savedId(await savedReview.json(), 'review_id');
    expect(reviewId).not.toBe(APPROVED_REVIEW_ID);
    await expect(openModal(page)).toHaveCount(0, { timeout: 20_000 });
    expect(await publicState(request)).toEqual(before);

    // The saved text is what the editor shows when it is opened again.
    await rowButton(page, 'Edit review').click();
    await expect(field).toHaveValue(synopsis, { timeout: 20_000 });
    await openModal(page).getByRole('button', { name: 'Cancel' }).click();
    await expect(openModal(page)).toHaveCount(0);

    // Edit the status too, so that there are two parts to approve.
    await rowButton(page, 'Edit status').click();
    const select = openModal(page).locator('#status-select');
    await expect(select).toHaveValue('1', { timeout: 20_000 });
    await select.selectOption({ label: 'Limited' });
    const savedStatus = await clickAndAwaitWrite(
      page,
      openModal(page).getByRole('button', { name: /Save|Submit/ }),
      /^\/api\/status\/update$/
    );
    expect(savedStatus.status(), await savedStatus.text()).toBeLessThan(400);
    const statusId = savedId(await savedStatus.json(), 'status_id');
    expect(statusId).not.toBe(APPROVED_STATUS_ID);
    await expect(openModal(page)).toHaveCount(0, { timeout: 20_000 });

    await rowButton(page, 'Submit review').click();
    const submitted = await clickAndAwaitWrite(
      page,
      openModal(page).getByRole('button', { name: 'Submit Review' }),
      /^\/api\/re_review\/submit$/
    );
    expect(submitted.status(), await submitted.text()).toBeLessThan(400);
    await expect(openModal(page)).toHaveCount(0, { timeout: 20_000 });

    // Approve the review only.
    await page.getByRole('checkbox', { name: 'Curation mode' }).check();
    // The fixture assigns the batch to two users, so a curator sees the row twice.
    await rowButton(page, 'Approve review/status').first().click();
    const approve = openModal(page).getByRole('button', { name: 'Approve', exact: true });
    await expect(approve).toBeDisabled();
    await openModal(page).locator('#approveReviewSwitch').check();
    const approved = await clickAndAwaitWrite(page, approve, /^\/api\/re_review\/approve\/\d+$/);
    expect(approved.status(), await approved.text()).toBeLessThan(400);
    await expect(
      page.locator('.toast-body').filter({ hasText: 'status draft is still pending' })
    ).toBeVisible();

    expect(await publicState(request)).toEqual({ synopsis, category: before.category });
    const [status] = await readRows(request, `/api/status/${statusId}`, 'curator');
    expect(status.status_approved, 'the unticked status is still pending').toBe(0);
  });

  test('a failed save keeps the editor and the text', async ({ loggedInAs, request }) => {
    const before = await publicState(request);
    const page = await loggedInAs('curator');
    await openQueue(page);
    await failNextWrite(page, /\/api\/review\/update/);

    await rowButton(page, 'Edit review').click();
    const field = openModal(page).locator('#review-textarea-synopsis');
    await expect(field).toHaveValue(String(before.synopsis), { timeout: 20_000 });
    await field.fill('An hour of work.');
    const save = openModal(page).getByRole('button', { name: /Save Review/i });
    expect((await clickAndAwaitWrite(page, save, /^\/api\/review\/update$/)).status()).toBe(500);
    await expect(page.getByText(/Lock wait timeout/)).toBeVisible();
    await expect(field).toHaveValue('An hour of work.');

    const retried = await clickAndAwaitWrite(page, save, /^\/api\/review\/update$/);
    expect(retried.status(), await retried.text()).toBeLessThan(400);
    await expect(openModal(page)).toHaveCount(0, { timeout: 20_000 });
  });
});
