// app/tests/e2e/fixtures/curation.ts
//
// Helpers for specs that write curation data and read the result back through
// the API, because a screen can report success for a write that went wrong.
//
// These specs change entity 123 and re-seed it afterwards, so run them with
// `--workers=1`: Playwright has no lock across spec files.
import { execSync } from 'node:child_process';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import type { APIRequestContext, Locator, Page } from '@playwright/test';
import { expect } from './auth';
import { testUsers, type TestRole } from './test-users';

export const ENTITY_ID = 123;
/** The baseline's approved review and status of that entity. */
export const APPROVED_REVIEW_ID = 123;
export const APPROVED_STATUS_ID = 123;

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..', '..', '..', '..');

export function reseedBaseline(): void {
  execSync('make _playwright-seed-e2e-baseline', { cwd: REPO_ROOT, stdio: 'pipe' });
}

export function reseedUsers(): void {
  execSync('make _playwright-seed-users', { cwd: REPO_ROOT, stdio: 'pipe' });
}

export async function apiToken(
  request: APIRequestContext,
  role: TestRole = 'curator'
): Promise<string> {
  const { username, password } = testUsers[role];
  const res = await request.post('/api/auth/authenticate', {
    data: { user_name: username, password },
  });
  expect(res.ok(), `${role} login for the API assertion -> ${res.status()}`).toBeTruthy();
  const parsed: unknown = JSON.parse((await res.text()).trim());
  return Array.isArray(parsed) ? String(parsed[0]) : String(parsed);
}

type Row = Record<string, unknown>;

/** Rows of a GET, as the given role, or as an anonymous reader. */
export async function readRows(
  request: APIRequestContext,
  path: string,
  role?: TestRole
): Promise<Row[]> {
  const headers = role ? { Authorization: `Bearer ${await apiToken(request, role)}` } : undefined;
  const res = await request.get(path, { headers });
  expect(res.ok(), `GET ${path} -> ${res.status()}`).toBeTruthy();
  const body = (await res.json()) as Row[] | { data: Row[] };
  return Array.isArray(body) ? body : body.data;
}

/** What a reader sees: only approved, current data. */
export async function publicState(request: APIRequestContext) {
  const [[review], [status]] = await Promise.all([
    readRows(request, `/api/entity/${ENTITY_ID}/review`),
    readRows(request, `/api/entity/${ENTITY_ID}/status`),
  ]);
  return { synopsis: review?.synopsis, category: status?.category };
}

/** The id of the row a save was stored in, from `{ entry: { <key>: ... } }`. */
export function savedId(body: unknown, key: 'review_id' | 'status_id'): number {
  // A review save answers `entry: [{ review_id }]`, a status save `entry: [id]`.
  let value: unknown = (body as { entry?: unknown })?.entry;
  if (Array.isArray(value)) value = value[0];
  if (value !== null && typeof value === 'object') value = (value as Row)[key];
  if (Array.isArray(value)) value = value[0];
  expect(value, `${key} in ${JSON.stringify(body)}`).toEqual(expect.any(Number));
  return value as number;
}

export function openModal(page: Page): Locator {
  return page.locator('.modal.show');
}

/** Click, and return the write it caused. */
export async function clickAndAwaitWrite(page: Page, button: Locator, path: RegExp) {
  await expect(button).toBeEnabled({ timeout: 20_000 });
  const response = page.waitForResponse(
    (r) => path.test(new URL(r.url()).pathname) && ['PUT', 'POST'].includes(r.request().method()),
    { timeout: 30_000 }
  );
  await button.click();
  return response;
}

/** Answer the next matching write with a 500, as a lock timeout would. */
export async function failNextWrite(page: Page, path: RegExp): Promise<void> {
  let done = false;
  await page.route(path, async (route) => {
    if (done || !['PUT', 'POST'].includes(route.request().method())) return route.fallback();
    done = true;
    await route.fulfill({
      status: 500,
      contentType: 'application/problem+json',
      body: JSON.stringify({ title: 'Internal Server Error', detail: 'Lock wait timeout' }),
    });
  });
}
