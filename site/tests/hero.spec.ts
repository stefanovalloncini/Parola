import { expect, test } from "@playwright/test";

const screens = [
  { width: 1440, height: 900 },
  { width: 1280, height: 720 },
  { width: 1024, height: 768 },
  { width: 390, height: 844 },
  { width: 360, height: 740 },
];

for (const path of ["/", "/it/"]) {
  for (const screen of screens) {
    test(`${path} opens on the name, the button and the app at ${screen.width}×${screen.height}`, async ({
      page,
    }) => {
      await page.setViewportSize(screen);
      await page.goto(path);
      const hero = page.locator("[data-hero]");
      await expect(hero.locator("h1")).toBeInViewport({ ratio: 1 });
      await expect(hero.locator(".buttons a").first()).toBeInViewport({ ratio: 1 });
      await expect(page.locator("[data-app] img")).toBeInViewport();
    });
  }

  for (const width of [1440, 390]) {
    test(`${path} gives the app the width of the page at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 900 });
      await page.goto(path);
      const fit = await page.evaluate(() => {
        const box = (selector: string) => document.querySelector(selector)?.getBoundingClientRect();
        const app = box("[data-app] img");
        const header = box("[data-header] .container");
        return {
          left: (app?.left ?? 0) - (header?.left ?? 0),
          right: (app?.right ?? 0) - (header?.right ?? 0),
          above: (app?.top ?? 0) - (box("[data-hero]")?.bottom ?? 0),
          below: (box("#features")?.top ?? 0) - (app?.bottom ?? 0),
        };
      });
      expect(Math.abs(fit.left)).toBeLessThan(1);
      expect(Math.abs(fit.right)).toBeLessThan(1);
      expect(fit.above).toBeGreaterThanOrEqual(0);
      expect(fit.below).toBeGreaterThanOrEqual(0);
    });
  }

  test(`${path} the header button goes where the first button goes`, async ({ page }) => {
    await page.goto(path);
    const first = page.locator("[data-hero] .buttons a").first();
    const header = page.locator("[data-header] [data-get]");
    expect(await header.getAttribute("href")).toBe(await first.getAttribute("href"));
    const label = (await header.textContent())?.trim() ?? "";
    expect(label).not.toBe("");
    expect((await first.textContent())?.trim().startsWith(label)).toBe(true);
  });
}
