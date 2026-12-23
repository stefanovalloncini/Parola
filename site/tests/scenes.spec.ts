import { expect, test } from "@playwright/test";

test("the karaoke card lights words on its own when it is on screen", async ({ page }) => {
  await page.goto("/");
  const card = page.locator("[data-karaoke]");
  await card.scrollIntoViewIfNeeded();
  await expect.poll(() => card.locator(".is-spoken").count(), { timeout: 5000 }).toBeGreaterThan(3);
});

test("clicking a word in the karaoke card jumps to it", async ({ page }) => {
  await page.goto("/");
  const card = page.locator("[data-karaoke]");
  await card.scrollIntoViewIfNeeded();
  await card.locator("[data-s]").nth(12).click();
  await expect.poll(() => card.locator(".is-spoken").count()).toBeGreaterThanOrEqual(12);
});

for (const path of ["/", "/it/"]) {
  test(`${path} screenshot rows bleed the window off the far edge`, async ({ page }) => {
    await page.setViewportSize({ width: 1440, height: 900 });
    await page.goto(path);
    const rows = await page.locator("article.row").evaluateAll((articles) =>
      articles.map((row) => {
        const figure = row.querySelector("figure")?.getBoundingClientRect();
        const img = row.querySelector("figure img")?.getBoundingClientRect();
        const text = row.querySelector(".text")?.getBoundingClientRect();
        if (!figure || !img || !text) return "missing";
        const flip = row.classList.contains("flip");
        const bled = flip ? img.left < figure.left - 20 : img.right > figure.right + 20;
        const side = flip ? text.left > figure.right : text.right < figure.left;
        return bled && side ? "ok" : "flat";
      }),
    );
    expect(rows).toEqual(["ok", "ok"]);
  });

  test(`${path} screenshot rows stack on a phone`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await page.goto(path);
    const stacked = await page.locator("article.row").evaluateAll((articles) =>
      articles.every((row) => {
        const figure = row.querySelector("figure")?.getBoundingClientRect();
        const text = row.querySelector(".text")?.getBoundingClientRect();
        return Boolean(figure && text && text.bottom <= figure.top && figure.width > 300);
      }),
    );
    expect(stacked).toBe(true);
  });
}
