import { expect, test, type Page } from "@playwright/test";
import sharp from "sharp";
import type { Films } from "../src/data/films";

const video = (page: Page) => page.locator("[data-app] video");
const button = (page: Page) => page.locator("[data-app] [data-toggle]");

async function plays(page: Page): Promise<void> {
  await expect
    .poll(() => video(page).evaluate((film: HTMLVideoElement) => film.currentTime))
    .toBeGreaterThan(0.2);
  expect(await paused(page)).toBe(false);
}

function paused(page: Page): Promise<boolean> {
  return video(page).evaluate((film: HTMLVideoElement) => film.paused);
}

function filmsAsked(page: Page): string[] {
  const names: string[] = [];
  page.on("request", (request) => {
    const name = /_astro\/(app-[a-z]+)\..*mp4$/.exec(request.url())?.[1];
    if (name) names.push(name);
  });
  return names;
}

for (const path of ["/", "/it/"]) {
  test(`${path} plays the film while it is on screen`, async ({ page }) => {
    await page.goto(path);
    await plays(page);
    await expect(button(page)).toBeVisible();
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await expect.poll(() => paused(page)).toBe(true);
    await page.evaluate(() => window.scrollTo(0, 0));
    await expect.poll(() => paused(page)).toBe(false);
  });

  test(`${path} pauses the film from the keyboard and leaves it paused`, async ({ page }) => {
    await page.goto(path);
    await plays(page);
    const label = (await button(page).innerText()).trim();
    await button(page).focus();
    await page.keyboard.press("Enter");
    await expect.poll(() => paused(page)).toBe(true);
    await expect(button(page)).not.toHaveText(label);
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await page.waitForTimeout(200);
    await page.evaluate(() => window.scrollTo(0, 0));
    await page.waitForTimeout(400);
    expect(await paused(page)).toBe(true);
    await button(page).focus();
    await page.keyboard.press("Space");
    await expect.poll(() => paused(page)).toBe(false);
    await expect(button(page)).toHaveText(label);
  });

  test(`${path} keeps every film light`, async ({ page, request }) => {
    await page.goto(path);
    const films = JSON.parse((await video(page).getAttribute("data-films")) ?? "") as Films;
    for (const url of [films.light, films.dark].flatMap(({ av1, h264 }) => [av1, h264])) {
      const response = await request.get(url);
      expect(response.status(), url).toBe(200);
      expect((await response.body()).length, url).toBeLessThan(1_500_000);
    }
  });

  for (const colorScheme of ["light", "dark"] as const) {
    test(`${path} starts the ${colorScheme} film on its still`, async ({ page }) => {
      await page.emulateMedia({ colorScheme });
      await page.setViewportSize({ width: 1440, height: 1200 });
      await page.goto(path);
      await plays(page);
      await button(page).click();
      await video(page).evaluate(async (film: HTMLVideoElement) => {
        const landed = new Promise((resolve) =>
          film.addEventListener("seeked", resolve, { once: true }),
        );
        film.currentTime = 0;
        await landed;
      });
      const box = page.locator("[data-app] .window");
      const film = await box.screenshot();
      await video(page).evaluate((element) => (element.style.visibility = "hidden"));
      const still = await box.screenshot();
      const [a, b] = await Promise.all(
        [film, still].map((png) => sharp(png).removeAlpha().blur(4).raw().toBuffer()),
      );
      const apart = a?.map((value, i) => Math.abs(value - (b?.[i] ?? 0))) ?? [];
      const far = apart.filter((difference) => difference > 5).length / apart.length;
      expect(far).toBeLessThan(0.01);
    });
  }
}

test("the sound line flows with the film and rests with it", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 1300 });
  await page.goto("/");
  await plays(page);
  const strip = page.locator("[data-sound='film'] .strip");
  const place = () => strip.evaluate((line) => line.getBoundingClientRect().left);
  const moved = async () => {
    const before = await place();
    await page.waitForTimeout(300);
    return (await place()) - before;
  };
  expect(await moved()).toBeLessThan(-1);

  await button(page).click();
  await expect.poll(() => paused(page)).toBe(true);
  await page.waitForTimeout(100);
  expect(await moved()).toBe(0);

  await button(page).click();
  await expect.poll(() => paused(page)).toBe(false);
  await expect.poll(moved).toBeLessThan(-1);

  await page.locator("[data-app] .window").evaluate((film) =>
    window.scrollTo({
      top: film.getBoundingClientRect().top + window.scrollY,
      behavior: "instant",
    }),
  );
  await expect.poll(moved).toBe(0);
  expect(await paused(page)).toBe(false);
});

test("the sound line at the end waits to be seen, then writes on and rests", async ({ page }) => {
  await page.goto("/");
  await plays(page);
  const strip = page.locator("[data-sound='end'] .strip");
  const place = () => strip.evaluate((line) => line.getBoundingClientRect().left);
  const state = () => strip.evaluate((line) => line.getAnimations()[0]?.playState);
  const before = await place();
  expect(await state()).toBe("paused");
  await page.evaluate(() => window.scrollTo({ top: document.body.scrollHeight }));
  await expect.poll(state).toBe("running");
  await expect.poll(state, { timeout: 8000 }).toBe("finished");
  expect(await place()).toBeLessThan(before - 100);
});

test("the film follows the page's appearance", async ({ page }) => {
  const asked = filmsAsked(page);
  await page.emulateMedia({ colorScheme: "dark" });
  await page.goto("/");
  await plays(page);
  expect(asked).toEqual(["app-dark"]);
  await page.emulateMedia({ colorScheme: "light" });
  await expect.poll(() => asked).toEqual(["app-dark", "app-light"]);
  await plays(page);
});

test("neither the film nor what follows it moves as the page loads", async ({ page }) => {
  await page.goto("/");
  await plays(page);
  const moved = await page.evaluate(
    () =>
      new Promise<string[]>((resolve) => {
        const film = document.querySelector("[data-app]");
        const names: string[] = [];
        // A font that arrives late may still settle the words above the film.
        new PerformanceObserver((list) => {
          for (const entry of list.getEntries()) {
            const { sources } = entry as unknown as { sources: { node: Node | null }[] };
            for (const { node } of sources) {
              if (!film || !node) continue;
              const after = film.compareDocumentPosition(node) & Node.DOCUMENT_POSITION_FOLLOWING;
              if (film.contains(node) || after) names.push(node.nodeName);
            }
          }
        }).observe({ type: "layout-shift", buffered: true });
        setTimeout(() => resolve(names), 500);
      }),
  );
  expect(moved).toEqual([]);
});

test.describe("reduced motion", () => {
  test.use({ reducedMotion: "reduce" });

  test("shows the still, without loading a film", async ({ page }) => {
    const asked = filmsAsked(page);
    await page.goto("/");
    await page.waitForLoadState("networkidle");
    await expect(page.locator("[data-app] img")).toBeVisible();
    await expect(video(page)).toBeHidden();
    await expect(button(page)).toBeHidden();
    const sounds = await page.locator("[data-sound]").all();
    expect(sounds.length).toBe(2);
    for (const sound of sounds) {
      await expect(sound).toBeVisible();
      await expect(sound).toHaveAttribute("aria-hidden", "true");
      expect(await sound.evaluate((line) => line.getAnimations({ subtree: true }).length)).toBe(0);
    }
    expect(asked).toEqual([]);
  });
});
