// app/tests/e2e/auth.login-error.spec.ts
import { test, expect } from './fixtures/auth';
import type { Locator, Page } from '@playwright/test';

type ViewportCase = {
  name: string;
  width: number;
  height: number;
};

const viewports: ViewportCase[] = [
  { name: 'desktop', width: 1440, height: 900 },
  { name: 'mobile', width: 390, height: 740 },
];

async function submitBadLogin(page: Page) {
  await page.goto('/Login');
  await page.getByPlaceholder('User').fill('nopelogin');
  await page.getByPlaceholder('Password').fill('also-nope-pw');
  await page.getByRole('button', { name: /^Login$/ }).click();
}

async function visibleBox(locator: Locator) {
  await expect(locator).toBeVisible();
  const box = await locator.boundingBox();
  expect(box).not.toBeNull();
  if (!box) {
    throw new Error('Expected visible element to have a bounding box');
  }
  return box;
}

test.describe('sign-in errors', () => {
  for (const viewport of viewports) {
    test(`a bad login is explained beside the form on ${viewport.name}`, async ({ page }) => {
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      await submitBadLogin(page);

      const alert = page
        .getByRole('alert')
        .filter({ hasText: /User or password wrong\.|Authentication failed\./ });
      const alertBox = await visibleBox(alert);
      // The message stays with the form and is not repeated as a toast.
      await expect(page.locator('.toast')).toHaveCount(0);

      const navbarBox = await visibleBox(page.locator('.app-navbar__bar').first());
      const footerBox = await visibleBox(page.locator('.app-footer__bar').first());

      expect(alertBox.y).toBeGreaterThanOrEqual(navbarBox.y + navbarBox.height);
      expect(alertBox.y + alertBox.height).toBeLessThanOrEqual(footerBox.y);
      expect(alertBox.x).toBeGreaterThanOrEqual(8);
      expect(alertBox.x + alertBox.width).toBeLessThanOrEqual(viewport.width - 8);
    });
  }
});
