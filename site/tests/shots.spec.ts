import { existsSync } from "node:fs";
import { expect, test, type Locator, type Page } from "@playwright/test";

interface Sources {
  dark: string[];
  light: string[];
  current: string;
}

async function sourcesOf(picture: Locator): Promise<Sources> {
  return picture.evaluate((element) => {
    const urls = (dark: boolean) =>
      [...element.querySelectorAll("source")]
        .filter((source) => source.media.includes("prefers-color-scheme: dark") === dark)
        .flatMap((source) =>
          source.srcset
            .split(",")
            .map((part) => new URL(part.trim().split(" ")[0] ?? "", location.href).href),
        );
    const img = element.querySelector("img");
    return {
      dark: urls(true),
      light: [...urls(false), new URL(img?.getAttribute("src") ?? "", location.href).href],
      current: img?.currentSrc ?? "",
    };
  });
}

const themed = "picture:has(source[media*='prefers-color-scheme: dark'])";

async function visibleThemed(page: Page): Promise<Locator[]> {
  const app = page.locator(`[data-app] ${themed}`);
  const library = page.locator(`#library ${themed}`);
  await library.scrollIntoViewIfNeeded();
  await page.waitForTimeout(300);
  return [app, library];
}

test.describe("dark scheme", () => {
  test.use({ colorScheme: "dark" });

  test("every capture with a dark twin offers it", async ({ page }) => {
    for (const path of ["/", "/it/"]) {
      await page.goto(path);
      expect(await page.locator(themed).count(), path).toBe(6);
    }
  });

  test("the visible shots are the dark captures", async ({ page }) => {
    await page.goto("/");
    for (const picture of await visibleThemed(page)) {
      const { dark, current } = await sourcesOf(picture);
      expect(dark).toContain(current);
    }
  });

  test("no light capture is downloaded", async ({ page }) => {
    const requested: string[] = [];
    page.on("request", (request) => requested.push(request.url()));
    await page.goto("/");
    const lightOnly = new Set<string>();
    for (const picture of await page.locator(themed).all()) {
      await picture.evaluate((element) =>
        element.scrollIntoView({ behavior: "instant", block: "center" }),
      );
      await expect
        .poll(() => picture.evaluate((element) => element.querySelector("img")?.complete ?? false))
        .toBe(true);
      const { dark, light, current } = await sourcesOf(picture);
      expect(dark).toContain(current);
      light.filter((url) => !dark.includes(url)).forEach((url) => lightOnly.add(url));
    }
    expect(requested.filter((url) => lightOnly.has(url))).toEqual([]);
  });

  test("the first image is not double-fetched", async ({ page }) => {
    const requested: string[] = [];
    page.on("request", (request) => requested.push(request.url()));
    await page.goto("/");
    await page.waitForLoadState("networkidle");
    const app = page.locator(`[data-app] ${themed}`);
    const { dark, light } = await sourcesOf(app);
    const lightOnly = light.filter((url) => !dark.includes(url));
    expect(requested.filter((url) => lightOnly.includes(url))).toEqual([]);
    expect(requested.some((url) => dark.includes(url))).toBe(true);
  });

  test("phones get a smaller app capture than desktops", async ({ page }) => {
    const widthOf = async () => {
      await page.goto("/");
      const app = page.locator(`[data-app] ${themed} img`);
      await expect.poll(() => app.evaluate((img: HTMLImageElement) => img.complete)).toBe(true);
      return app.evaluate((img: HTMLImageElement) => img.naturalWidth);
    };
    await page.setViewportSize({ width: 1440, height: 900 });
    const desktop = await widthOf();
    await page.setViewportSize({ width: 390, height: 844 });
    const phone = await widthOf();
    expect(phone).toBeLessThan(desktop);
  });
});

test.describe("light scheme", () => {
  test.use({ colorScheme: "light" });

  test("the visible shots stay the light captures", async ({ page }) => {
    await page.goto("/");
    for (const picture of await visibleThemed(page)) {
      const { light, current } = await sourcesOf(picture);
      expect(light).toContain(current);
    }
  });

  test("the shots follow a switch to dark without a reload", async ({ page }) => {
    await page.goto("/");
    const app = page.locator(`[data-app] ${themed}`);
    expect((await sourcesOf(app)).light).toContain((await sourcesOf(app)).current);
    await page.emulateMedia({ colorScheme: "dark" });
    await expect
      .poll(async () => {
        const { dark, current } = await sourcesOf(app);
        return dark.includes(current);
      })
      .toBe(true);
  });

  test("the Italian page uses the Italian captures where they exist", async ({ page }) => {
    const lightOf = async (path: string, selector: string) => {
      await page.goto(path);
      return (await sourcesOf(page.locator(`${selector} picture`).first())).light;
    };
    const captures = {
      "[data-app]": "transcript",
      "#library": "library",
      "#summary": "summary",
      "#iphone": "iphone-record",
    };
    for (const [selector, name] of Object.entries(captures)) {
      const english = await lightOf("/", selector);
      const italian = await lightOf("/it/", selector);
      const own = existsSync(`src/assets/shots/it/${name}-light.png`);
      expect(
        italian.filter((url) => english.includes(url)),
        selector,
      ).toEqual(own ? [] : english);
    }
  });

  test("every capture carries a description", async ({ page }) => {
    for (const path of ["/", "/it/"]) {
      await page.goto(path);
      const alts = await page
        .locator("[data-app] picture img, #features picture img")
        .evaluateAll((images) => images.map((img) => img.getAttribute("alt") ?? ""));
      expect(alts.length, path).toBe(6);
      expect(
        alts.filter((alt) => alt.length < 20),
        path,
      ).toEqual([]);
    }
  });
});
