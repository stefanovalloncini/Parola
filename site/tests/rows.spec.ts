import { expect, test } from "@playwright/test";

for (const path of ["/", "/it/"]) {
  test(`${path} screenshot rows show the whole window beside the text`, async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto(path);
    const rows = await page.locator("#features > article").evaluateAll((articles) =>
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
    const stacked = await page.locator("#features > article").evaluateAll((articles) =>
      articles.map((row) => {
        const figure = row.querySelector("figure")?.getBoundingClientRect();
        const text = row.querySelector(".text")?.getBoundingClientRect();
        return Boolean(figure && text && text.bottom <= figure.top && figure.width > 300);
      }),
    );
    expect(stacked).toEqual([true, true]);
  });
}
