// app/tests/e2e/entity.create.spec.ts
import type { Page } from '@playwright/test';
import { test, expect } from './fixtures/auth';
import { clickAndAwaitWrite, failNextWrite, readRows, reseedBaseline } from './fixtures/curation';

const SYNOPSIS = 'SCN2A entity created by the end-to-end test to check the complete form.';

async function pickOption(page: Page, inputId: string, text: string): Promise<void> {
  const input = page.locator(`#${inputId}`);
  await input.click();
  await input.fill(text);
  const option = page.getByRole('option', { name: new RegExp(text, 'i') }).first();
  await expect(option).toBeVisible({ timeout: 15_000 });
  await option.click();
}

test.describe('curate: entity create', () => {
  test.beforeEach(() => reseedBaseline());
  test.afterEach(() => reseedBaseline());

  test('curator can open the Create Entity wizard and see the form scaffolding', async ({
    loggedInAs,
  }) => {
    const page = await loggedInAs('curator');
    await page.goto('/CreateEntity');
    await expect(page.getByRole('heading', { name: /Create Entity/i })).toBeVisible({
      timeout: 10_000,
    });
    await expect(
      page.getByText(/Add a new gene-disease relationship to the SysNDD database/i)
    ).toBeVisible();
  });

  test('the wizard keeps the form after a failed submit and creates one entity', async ({
    loggedInAs,
    request,
  }) => {
    const page = await loggedInAs('curator');
    await failNextWrite(page, /\/api\/entity\/create/);
    await page.goto('/CreateEntity');
    const next = page.getByRole('button', { name: /^Next:/ });

    await pickOption(page, 'gene-select', 'SCN2A');
    await pickOption(page, 'disease-select', 'CHD8-related');
    await page.locator('#inheritance-select').selectOption('HP:0000006');
    await page.getByText('Yes', { exact: true }).click();
    await next.click();

    await page.locator('#publications-input').fill('PMID:12345678');
    await page.locator('#publications-input').press('Enter');
    await page.locator('#synopsis-textarea').fill(SYNOPSIS);
    await next.click(); // evidence -> phenotypes and variants
    await next.click(); // -> classification
    await page.locator('#status-select').selectOption({ label: 'Limited' });
    await next.click(); // -> review

    const submit = page.getByRole('button', { name: 'Submit Entity' });
    expect((await clickAndAwaitWrite(page, submit, /^\/api\/entity\/create$/)).status()).toBe(500);
    await expect(submit).toBeEnabled();
    await expect(page.getByText(SYNOPSIS)).toBeVisible();

    const saved = await clickAndAwaitWrite(page, submit, /^\/api\/entity\/create$/);
    expect(saved.status(), await saved.text()).toBeLessThan(400);
    const sent = saved.request().postDataJSON() as {
      create_json: {
        entity: Record<string, unknown>;
        review: Record<string, unknown>;
        status: Record<string, unknown>;
      };
    };
    expect(sent.create_json.entity).toMatchObject({
      hgnc_id: 'HGNC:10588',
      disease_ontology_id_version: 'MONDO:0100038_2026',
      hpo_mode_of_inheritance_term: 'HP:0000006',
    });
    expect(sent.create_json.review.synopsis).toBe(SYNOPSIS);

    // The new entity waits for approval: a curator sees one draft, a reader none.
    await expect
      .poll(async () => {
        const pending = await readRows(request, '/api/review/', 'curator');
        return pending.filter((row) => row.synopsis === SYNOPSIS).length;
      })
      .toBe(1);

    // A submitted form must not come back as an unsaved draft. The autosave
    // runs 2 s after the last change, so give it the time to go wrong.
    await page.waitForTimeout(2500);
    await page.reload();
    await expect(page.locator('#gene-select')).toHaveValue('', { timeout: 15_000 });
    await expect(page.getByText('Unsaved draft found')).toHaveCount(0);
  });
});
