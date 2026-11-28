import { expect, test } from "@playwright/test";

test.use({ reducedMotion: "reduce" });

test("reduced motion shows the whole karaoke line at rest", async ({ page }) => {
  await page.goto("/");
  const card = page.locator("[data-karaoke]");
  await card.scrollIntoViewIfNeeded();
  await page.waitForTimeout(400);
  const words = await card.locator("[data-s]").count();
  await expect(card.locator(".is-spoken")).toHaveCount(words);
  await expect(card.locator(".is-current")).toHaveCount(0);
});
