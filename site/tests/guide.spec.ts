import { existsSync, readdirSync } from "node:fs";
import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "@playwright/test";
import { technical } from "../src/data/technical";

const source = "../docs/guide";
const slugs = readdirSync(source)
  .filter((name) => name.endsWith(".md") && name !== "README.md")
  .map((name) => name.replace(/\.md$/, ""))
  .concat(technical);
const paths = ["/guide/", ...slugs.map((slug) => `/guide/${slug}/`)];

for (const path of paths) {
  test(`${path} loads clean and only from here`, async ({ page, baseURL }) => {
    const problems: string[] = [];
    page.on("console", (message) => {
      if (message.type() === "error") problems.push(message.text());
    });
    page.on("pageerror", (error) => problems.push(error.message));
    page.on("request", (request) => {
      const { origin, protocol } = new URL(request.url());
      if (protocol.startsWith("http") && origin !== baseURL) problems.push(request.url());
    });
    await page.goto(path);
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await page.waitForLoadState("networkidle");
    await expect(page.locator("h1")).toHaveCount(1);
    await expect(page.locator("html")).toHaveAttribute("lang", "en");
    expect(problems).toEqual([]);
  });

  test(`${path} links lead to a page and a heading that exist`, async ({ page, request }) => {
    await page.goto(path);
    const hrefs = await page
      .locator("main a")
      .evaluateAll((anchors) => anchors.map((anchor) => (anchor as HTMLAnchorElement).href));
    const own = new URL(page.url()).origin;
    for (const href of new Set(hrefs.filter((link) => link.startsWith(own)))) {
      const { pathname, hash } = new URL(href);
      const response = await request.get(pathname);
      expect(response.status(), href).toBe(200);
      if (hash) expect(await response.text(), href).toContain(`id="${hash.slice(1)}"`);
    }
  });

  for (const width of [360, 768, 1280]) {
    test(`${path} fits a window ${width} points wide`, async ({ page }) => {
      await page.setViewportSize({ width, height: 900 });
      await page.goto(path);
      const over = await page.evaluate(
        () => document.documentElement.scrollWidth - document.documentElement.clientWidth,
      );
      expect(over).toBeLessThanOrEqual(0);
    });
  }
}

test("the menu has every page, marks this one, and leads on to the next", async ({ page }) => {
  await page.goto("/guide/first-transcript/");
  const menu = page.getByRole("navigation", { name: "Guide" });
  const listed = await menu
    .locator("li a")
    .evaluateAll((anchors) => anchors.map((anchor) => anchor.getAttribute("href") ?? ""));
  expect([...listed].sort()).toEqual(paths.slice(1).sort());
  await expect(menu.locator("[aria-current=page]")).toHaveText("Your first transcript");
  await page.locator("article footer").getByRole("link").first().click();
  await expect(page).toHaveURL(
    new RegExp(`${listed[listed.indexOf("/guide/first-transcript/") + 1]}$`),
  );
});

test("Edit this page names the file the page is made from", async ({ page }) => {
  for (const slug of slugs) {
    await page.goto(`/guide/${slug}/`);
    const href = await page.getByRole("link", { name: "Edit this page" }).getAttribute("href");
    const file = /\/edit\/main\/(docs\/.+)$/.exec(href ?? "")?.[1] ?? "";
    expect(existsSync(`../${file}`), href ?? slug).toBe(true);
  }
});

test("pictures follow the light and the dark appearance", async ({ page }) => {
  await page.goto("/guide/correct-a-transcript/");
  const picture = page.locator("article img").first();
  await picture.scrollIntoViewIfNeeded();
  const shown = () => picture.evaluate((image: HTMLImageElement) => image.currentSrc);
  await page.emulateMedia({ colorScheme: "light" });
  await expect.poll(shown).toContain("transcript-light");
  await page.emulateMedia({ colorScheme: "dark" });
  await expect.poll(shown).toContain("transcript-dark");
});

test("both languages lead to the guide, and it leads back to a page that exists", async ({
  page,
}) => {
  for (const home of ["/", "/it/"]) {
    await page.goto(home);
    await page
      .locator("header")
      .getByRole("link", { name: /^Gui(de|da)$/ })
      .click();
    await expect(page).toHaveURL(/\/guide\/$/);
  }
  await page.goto("/guide/dictate/");
  await page.locator("header").getByRole("link", { name: "Italiano" }).click();
  await expect(page).toHaveURL(existsSync(`${source}/it/dictate.md`) ? /\/it\/guide\// : /\/it\/$/);
});

test("on a phone the list of pages is one tap away", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await page.goto("/guide/dictate/");
  await expect(page.locator("header").getByRole("link", { name: "Guide" })).toBeVisible();
  await page.getByRole("link", { name: "All pages of the guide" }).click();
  await expect(page).toHaveURL(/\/guide\/$/);
});

for (const path of [
  "/guide/",
  "/guide/first-transcript/",
  "/guide/keyboard-shortcuts/",
  "/guide/automation/",
  "/guide/features/",
  "/guide/mcp/",
  "/guide/accuracy/",
]) {
  test(`${path} has no axe violations`, async ({ page }) => {
    await page.goto(path);
    const { violations } = await new AxeBuilder({ page })
      .withTags(["wcag2a", "wcag2aa", "wcag21aa"])
      .analyze();
    expect(violations.map(({ id, nodes }) => `${id}: ${nodes[0]?.target.join(" ")}`)).toEqual([]);
  });
}
