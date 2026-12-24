import { readFileSync } from "node:fs";
import { expect, test } from "@playwright/test";
import { links, released } from "../src/data/links";

const repository = new URL("../../", import.meta.url);
const read = (name: string) => readFileSync(new URL(name, repository), "utf8");

for (const path of ["/", "/it/"]) {
  test(`${path} shows the README's build steps, and copies them`, async ({ page, context }) => {
    await context.grantPermissions(["clipboard-read", "clipboard-write"]);
    await page.goto(path);
    const steps = (await page.locator("[data-steps] code").textContent()) ?? "";
    expect(steps).toContain("git clone https://github.com/stefanovalloncini/Parola.git");
    expect(read("README.md")).toContain(`\`\`\`sh\n${steps}\n\`\`\``);
    const button = page.locator("[data-steps] button");
    const label = await button.innerText();
    await button.click();
    await expect(button).not.toHaveText(label);
    expect(await page.evaluate(() => navigator.clipboard.readText())).toBe(steps);
    await expect(button).toHaveText(label, { timeout: 4000 });
  });

  test(`${path} shows the first changes of the changelog, with their day`, async ({ page }) => {
    await page.goto(path);
    const news = page.locator("[data-changes]");
    const lines = await news.locator("li").allTextContents();
    expect(lines.length).toBe(3);
    const changelog = read("CHANGELOG.md").replace(/[`*]/g, "");
    const found = lines.map((line) => changelog.indexOf(`- ${line}`));
    expect(found.every((place) => place > 0)).toBe(true);
    expect(found).toEqual([...found].sort((a, b) => a - b));
    await expect(news.locator("ul")).toHaveAttribute("lang", "en");
    await expect(news.locator("time")).toHaveAttribute("datetime", /^\d{4}-\d{2}-\d{2}$/);
    await expect(news.locator("time")).toHaveText(/\d{4}/);
  });

  test(`${path} takes the first button to the download, or to the build steps until there is one`, async ({
    page,
  }) => {
    await page.goto(path);
    const button = page.locator("[data-hero] .buttons a").first();
    if (released) {
      await expect(button).toHaveAttribute("href", links.download);
      return;
    }
    await button.click();
    await expect(page.locator("[data-steps]")).toBeInViewport({ ratio: 1 });
    await expect(page.locator("#build > h3")).toBeInViewport({ ratio: 1 });
  });
}

test("the header button on another page leads to the same place", async ({ page }) => {
  await page.goto("/it/privacy/");
  const button = page.locator("[data-header] [data-get]");
  if (released) {
    await expect(button).toHaveAttribute("href", links.download);
    return;
  }
  await button.click();
  await expect(page).toHaveURL(/\/it\/#build$/);
  await expect(page.locator("[data-steps]")).toBeInViewport({ ratio: 1 });
});
