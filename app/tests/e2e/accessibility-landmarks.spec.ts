import { expect, test } from '@playwright/test';

const landmarkRoutes = [
  { path: '/', name: 'Home' },
  { path: '/DataReleases', name: 'Data Releases' },
  { path: '/GeneNetworks', name: 'Gene Networks' },
];

const viewports = [
  { name: 'desktop', width: 1440, height: 900 },
  { name: 'mobile', width: 390, height: 844 },
];

for (const viewport of viewports) {
  test.describe(`public route landmarks — ${viewport.name}`, () => {
    test.beforeEach(async ({ page }) => {
      await page.setViewportSize({ width: viewport.width, height: viewport.height });
      await page.addInitScript(() => {
        localStorage.setItem(
          'sysndd-disclaimer',
          JSON.stringify({
            isAcknowledged: true,
            acknowledgmentTimestamp: new Date().toISOString(),
          })
        );
      });
    });

    for (const route of landmarkRoutes) {
      test(`${route.name} has one main and distinguishable navigation landmarks`, async ({
        page,
      }) => {
        await page.goto(route.path);

        await expect(page.getByRole('main')).toHaveCount(1);
        await expect(page.getByRole('navigation', { name: 'Primary navigation' })).toBeVisible();
        await expect(page.getByRole('navigation', { name: 'Footer navigation' })).toBeVisible();
      });
    }

    test('MCP code regions are named and wrap instead of scrolling', async ({ page }) => {
      await page.goto('/mcp');

      const codeRegions = page.locator('.mcp-code:visible');
      await expect(codeRegions).toHaveCount(3);

      for (let index = 0; index < 3; index += 1) {
        const region = codeRegions.nth(index);
        await expect(region).toHaveAttribute('aria-label', /.+/);
        // Without a scroll area nothing is out of reach of the keyboard.
        const hidden = await region.evaluate((el) => el.scrollWidth - el.clientWidth);
        expect(hidden).toBeLessThanOrEqual(0);
      }
    });

    test('Gene Networks exposes a keyboard-operable splitter', async ({ page }) => {
      await page.goto('/GeneNetworks');

      const separator = page.getByRole('separator', {
        name: 'Resize gene network and cluster table',
      });
      if (viewport.name === 'mobile') {
        // Phones stack the two panes, so there is nothing to resize.
        await expect(page.getByRole('heading', { level: 1 }).first()).toBeVisible();
        await expect(separator).toBeHidden();
        return;
      }
      await expect(separator).toBeVisible();
      await expect(separator).toHaveAttribute('aria-orientation', 'vertical');
      await expect(separator).toHaveAttribute('aria-valuemin', '25');
      await expect(separator).toHaveAttribute('aria-valuemax', '75');

      await separator.focus();
      const initialValue = Number(await separator.getAttribute('aria-valuenow'));
      await page.keyboard.press('ArrowRight');
      await expect(separator).toHaveAttribute('aria-valuenow', String(initialValue + 2));
      await page.keyboard.press('Home');
      await expect(separator).toHaveAttribute('aria-valuenow', '25');
      await page.keyboard.press('End');
      await expect(separator).toHaveAttribute('aria-valuenow', '75');
    });
  });
}
