import { expect, test } from "@playwright/test";

for (const path of ["/", "/it/"]) {
  test(`${path} screenshot rows show the whole window beside the text`, async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto(path);
    const rows = await page.locator("#library, #summary").evaluateAll((articles) =>
      articles.map((row) => {
        const figure = row.querySelector("figure")?.getBoundingClientRect();
        const img = row.querySelector("figure img")?.getBoundingClientRect();
        const text = row.querySelector(".text")?.getBoundingClientRect();
        if (!figure || !img || !text) return "missing";
        const whole = img.left >= figure.left - 1 && img.right <= figure.right + 1;
        const shape = Math.abs(img.width / img.height - 1180 / 760) < 0.01;
        return whole && shape && text.right < figure.left ? "ok" : "off";
      }),
    );
    expect(rows).toEqual(["ok", "ok"]);
  });

  test(`${path} screenshot rows stack on a phone`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto(path);
    const stacked = await page.locator("#library, #summary").evaluateAll((articles) =>
      articles.map((row) => {
        const figure = row.querySelector("figure")?.getBoundingClientRect();
        const text = row.querySelector(".text")?.getBoundingClientRect();
        return Boolean(figure && text && text.bottom <= figure.top && figure.width > 300);
      }),
    );
    expect(stacked).toEqual([true, true]);
  });

  for (const [width, shown] of [
    [1440, 3],
    [768, 3],
    [390, 2],
  ] as const) {
    test(`${path} stands ${shown} iPhone screens side by side at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 900 });
      await page.goto(path);
      const screens = await page.locator("#iphone figure img").evaluateAll((images) =>
        images
          .map((img) => img.getBoundingClientRect())
          .filter((box) => box.width > 0)
          .map(({ left, top, width, height }) => ({ left, top, width, height })),
      );
      expect(screens.length).toBe(shown);
      expect(new Set(screens.map(({ top }) => Math.round(top))).size).toBe(1);
      for (const [index, screen] of screens.entries()) {
        expect(screen.width).toBeGreaterThan(160);
        expect(screen.width / screen.height).toBeCloseTo(1320 / 2868, 2);
        const before = screens[index - 1];
        if (before) expect(screen.left).toBeGreaterThan(before.left + before.width);
      }
    });
  }
}
