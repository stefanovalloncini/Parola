import { expect, test } from "@playwright/test";

const pages = [
  { path: "/", lang: "en" },
  { path: "/privacy/", lang: "en" },
  { path: "/404", lang: "en" },
  { path: "/it/", lang: "it" },
  { path: "/it/privacy/", lang: "it" },
  { path: "/it/404.html", lang: "it" },
];
const homes = ["/", "/it/"];
const widths = [360, 390, 768, 1024, 1440];

for (const { path, lang } of pages) {
  test(`${path} renders without console errors`, async ({ page }) => {
    const errors: string[] = [];
    page.on("console", (message) => {
      if (message.type() === "error") errors.push(message.text());
    });
    page.on("pageerror", (error) => errors.push(error.message));
    await page.goto(path);
    await expect(page.locator("h1")).toHaveCount(1);
    await expect(page.locator("html")).toHaveAttribute("lang", lang);
    expect(errors).toEqual([]);
  });
}

for (const home of homes) {
  for (const width of widths) {
    test(`${home} has no horizontal overflow at ${width}px`, async ({ page }) => {
      await page.setViewportSize({ width, height: 900 });
      await page.goto(home);
      const worst = await page.evaluate(async () => {
        let max = 0;
        const step = window.innerHeight * 0.8;
        for (let y = 0; y < document.documentElement.scrollHeight; y += step) {
          window.scrollTo(0, y);
          await new Promise((resolve) => setTimeout(resolve, 60));
          max = Math.max(
            max,
            document.documentElement.scrollWidth - document.documentElement.clientWidth,
          );
        }
        return max;
      });
      expect(worst).toBeLessThanOrEqual(0);
    });
  }
}

test("the header keeps its blur in the production build", async ({ page }) => {
  await page.goto("/");
  await page.evaluate(() => window.scrollTo(0, 600));
  await expect(page.locator("[data-header]")).toHaveAttribute("data-scrolled", "");
  const filter = await page
    .locator("[data-header]")
    .evaluate((header) => getComputedStyle(header).backdropFilter);
  expect(filter).not.toBe("none");
});

test("the header sits on the sage hero, turns paper on scroll and takes a band's color", async ({
  page,
}) => {
  await page.goto("/");
  const header = page.locator("[data-header]");
  const channels = (color: string) => (color.match(/[\d.]+/g) ?? []).slice(0, 3).map(Number);
  const background = () => header.evaluate((element) => getComputedStyle(element).backgroundColor);
  const field = await page
    .locator("[data-hero]")
    .evaluate((hero) => getComputedStyle(hero).backgroundColor);
  expect(await background()).toBe(field);

  for (const y of [300, 1500, 2600]) {
    await page.evaluate((top) => window.scrollTo(0, top), y);
    await page.waitForTimeout(150);
    await expect(header).toHaveAttribute("data-scrolled", "");
    await expect(header).not.toHaveAttribute("data-over-dark", "");
  }
  const paper = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
  expect(channels(await background())).toEqual(channels(paper));

  await page.locator("#privacy").evaluate((band) => {
    window.scrollTo({
      top: band.getBoundingClientRect().top + window.scrollY + 200,
      behavior: "instant",
    });
  });
  await expect(header).toHaveAttribute("data-over-dark", "");
  const forest = await page
    .locator("#privacy")
    .evaluate((band) => getComputedStyle(band).backgroundColor);
  await expect
    .poll(async () => {
      const [a, b] = [channels(await background()), channels(forest)];
      return Math.max(...a.map((value, i) => Math.abs(value - (b[i] ?? 0))));
    })
    .toBeLessThan(12);
});

test("the page loads nothing from other servers", async ({ page, baseURL }) => {
  const foreign: string[] = [];
  page.on("request", (request) => {
    const url = new URL(request.url());
    if (url.origin !== new URL(baseURL ?? "").origin && url.protocol.startsWith("http")) {
      foreign.push(request.url());
    }
  });
  await page.goto("/");
  await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
  await page.waitForLoadState("networkidle");
  expect(foreign).toEqual([]);
});

for (const home of homes) {
  test(`internal links on ${home} resolve`, async ({ page, request }) => {
    await page.goto(home);
    const hrefs = await page
      .locator("a[href^='/']")
      .evaluateAll((anchors) => anchors.map((a) => a.getAttribute("href") ?? ""));
    for (const href of new Set(hrefs.map((h) => h.split("#")[0] || "/"))) {
      const response = await request.get(href);
      expect(response.status(), href).toBe(200);
    }
  });
}

test("the language link keeps the reader on the same page", async ({ page }) => {
  await page.goto("/privacy/");
  await page.locator("footer").getByRole("link", { name: "Italiano" }).click();
  await expect(page).toHaveURL(/\/it\/privacy\/$/);
  await page.locator("header").getByRole("link", { name: "English" }).click();
  await expect(page).toHaveURL(/\/privacy\/$/);
  await expect(page.locator("html")).toHaveAttribute("lang", "en");
});
