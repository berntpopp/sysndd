// app/tests/e2e/status.approve.spec.ts
import { test, expect } from './fixtures/auth';
import {
  ENTITY_ID,
  apiToken,
  clickAndAwaitWrite,
  failNextWrite,
  openModal,
  publicState,
  readRows,
  reseedBaseline,
} from './fixtures/curation';

test.describe('curate: status approval queue', () => {
  test.beforeEach(() => reseedBaseline());
  test.afterEach(() => reseedBaseline());

  test('approving a pending status publishes it, and a failed try says so', async ({
    loggedInAs,
    request,
  }) => {
    const before = await publicState(request);
    expect(before.category).toBe('Definitive');
    const created = await request.post('/api/status/create', {
      headers: { Authorization: `Bearer ${await apiToken(request)}` },
      data: {
        status_json: {
          entity_id: ENTITY_ID,
          category_id: 3,
          comment: 'Pending status of the end-to-end test',
          problematic: 0,
        },
      },
    });
    expect(created.ok(), await created.text()).toBeTruthy();

    const page = await loggedInAs('curator');
    await failNextWrite(page, /\/api\/status\/approve\//);
    await page.goto('/ApproveStatus');
    await page.getByRole('button', { name: `Approve status for entity ${ENTITY_ID}` }).click();
    const approve = openModal(page).getByRole('button', { name: 'Approve', exact: true });

    const refused = await clickAndAwaitWrite(page, approve, /^\/api\/status\/approve\/\d+$/);
    expect(refused.status()).toBe(500);
    await expect(openModal(page)).toBeVisible();
    expect(await publicState(request)).toEqual(before);

    const approved = await clickAndAwaitWrite(page, approve, /^\/api\/status\/approve\/\d+$/);
    expect(approved.status(), await approved.text()).toBeLessThan(400);
    await expect(openModal(page)).toHaveCount(0, { timeout: 20_000 });
    expect(await publicState(request)).toEqual({ ...before, category: 'Limited' });

    const pending = await readRows(request, '/api/status/', 'curator');
    expect(pending.filter((row) => row.entity_id === ENTITY_ID)).toEqual([]);
  });
});
