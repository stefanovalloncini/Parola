import { expect, test, type Locator } from "@playwright/test";

const screens = [
  { width: 1440, height: 900 },
  { width: 1280, height: 720 },
  { width: 1024, height: 768 },
  { width: 390, height: 844 },
  { width: 360, height: 740 },
];

for (const path of ["/", "/it/"]) {
  for (const screen of screens) {
    test(`${path} hero shows its headline and download at ${screen.width}×${screen.height}`, async ({
      page,
    }) => {
      await page.setViewportSize(screen);
      await page.goto(path);
      const hero = page.locator("[data-hero]");
      await expect(hero.locator("h1")).toBeInViewport({ ratio: 1 });
      const download = hero.locator(".buttons a").first();
      const bottom = await download.evaluate((link) => link.getBoundingClientRect().bottom);
      expect(bottom).toBeLessThanOrEqual(screen.height);
    });
  }

  for (const width of [1440, 390]) {
    test(`${path} hero capture overlaps into the page below at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 900 });
      await page.goto(path);
      const fit = await page.evaluate(() => {
        const hero = document.querySelector("[data-hero]")?.getBoundingClientRect();
        const shot = document.querySelector("[data-hero-shot] img")?.getBoundingClientRect();
        const next = document.querySelector("#features")?.getBoundingClientRect();
        return {
          below: (shot?.bottom ?? 0) - (hero?.bottom ?? 0),
          above: (hero?.bottom ?? 0) - (shot?.top ?? 0),
          clear: (next?.top ?? 0) - (shot?.bottom ?? 0),
        };
      });
      expect(fit.below).toBeGreaterThan(40);
      expect(fit.above).toBeGreaterThan(40);
      expect(fit.clear).toBeGreaterThanOrEqual(0);
    });
  }
}

test("the hero horizon runs edge to edge with the nib in the middle", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto("/");
  const fit = await page.locator("[data-hero] [data-horizon] svg").evaluate((svg) => {
    const box = svg.getBoundingClientRect();
    const nib = svg.querySelector("path")?.getBoundingClientRect();
    return {
      left: box.left,
      right: box.right - window.innerWidth,
      nib: (nib?.left ?? 0) + (nib?.width ?? 0) / 2 - window.innerWidth / 2,
    };
  });
  expect(fit.left).toBeLessThanOrEqual(0);
  expect(fit.right).toBeGreaterThanOrEqual(0);
  expect(Math.abs(fit.nib)).toBeLessThan(2);
});

async function barXs(horizon: Locator): Promise<string> {
  return horizon.evaluate((element) =>
    [...element.querySelectorAll("rect")].map((rect) => rect.getAttribute("x")).join(","),
  );
}

test("the closing horizon flows while the pointer is over it, the hero one stays still", async ({
  page,
}) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await page.goto("/");
  const hero = page.locator("[data-hero] [data-horizon]");
  const heroBefore = await barXs(hero);
  await hero.hover();
  await page.waitForTimeout(500);
  expect(await barXs(hero)).toBe(heroBefore);

  const close = page.locator("#download [data-horizon]");
  await close.scrollIntoViewIfNeeded();
  const closeBefore = await barXs(close);
  await close.hover();
  await expect.poll(() => barXs(close), { timeout: 3000 }).not.toBe(closeBefore);
});

test.describe("reduced motion", () => {
  test.use({ reducedMotion: "reduce" });

  test("the closing horizon stays still under the pointer", async ({ page }) => {
    await page.goto("/");
    const close = page.locator("#download [data-horizon]");
    await close.scrollIntoViewIfNeeded();
    const before = await barXs(close);
    await close.hover();
    await page.waitForTimeout(600);
    expect(await barXs(close)).toBe(before);
  });
});
