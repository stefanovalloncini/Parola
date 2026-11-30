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

test("feature scenes run only while they are on screen", async ({ page }) => {
  await page.goto("/");
  const scene = page.locator(".meeting[data-scene-loop]");
  await expect(scene).toHaveAttribute("data-state", "alert");
  await scene.scrollIntoViewIfNeeded();
  await expect.poll(() => scene.getAttribute("data-state"), { timeout: 5000 }).toBe("recording");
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
    expect(rows).toEqual(["ok", "ok", "ok"]);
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

test.describe("card scenes keep their parts apart", () => {
  test.use({ reducedMotion: "reduce" });

  for (const path of ["/", "/it/"]) {
    for (const width of [1440, 390, 360]) {
      test(`${path} MCP tool pill stays inside the card at ${width}px`, async ({ page }) => {
        await page.setViewportSize({ width, height: 900 });
        await page.goto(path);
        const fit = await page.locator(".mcp").evaluate((scene) => {
          const top = () => scene.querySelector(".you")?.getBoundingClientRect().top ?? 0;
          scene.dataset.state = "tool";
          const edge =
            scene.getBoundingClientRect().right - parseFloat(getComputedStyle(scene).paddingRight);
          const room =
            edge - (scene.querySelector(".tool")?.getBoundingClientRect().right ?? Infinity);
          const before = top();
          scene.dataset.state = "answer";
          return { room, shift: Math.abs(top() - before) };
        });
        expect(fit.room).toBeGreaterThan(-0.5);
        expect(fit.shift).toBeLessThan(0.5);
      });
    }

    for (const width of [1440, 390]) {
      test(`${path} meeting slide title clears the alert at ${width}px`, async ({ page }) => {
        await page.setViewportSize({ width, height: 900 });
        await page.goto(path);
        const gap = await page.locator(".meeting").evaluate((scene) => {
          scene.dataset.state = "alert";
          const title = scene.querySelector(".shared p");
          const range = document.createRange();
          range.selectNodeContents(title ?? scene);
          const alert = scene.querySelector(".alert")?.getBoundingClientRect();
          return (alert?.left ?? 0) - range.getBoundingClientRect().right;
        });
        expect(gap).toBeGreaterThan(4);
      });

      test(`${path} link sources never cover the link sheet at ${width}px`, async ({ page }) => {
        await page.setViewportSize({ width, height: 900 });
        await page.goto(path);
        const overlaps = await page.locator(".link").evaluate((scene) => {
          const hit = (a: DOMRect, b: DOMRect) => a.top < b.bottom && a.bottom > b.top;
          const sources = scene.querySelector(".sources");
          if (!sources || getComputedStyle(sources).display === "none") return [];
          return ["empty", "typing", "press", "fetching", "writing", "done"].filter((state) => {
            scene.dataset.state = state;
            const row = sources.getBoundingClientRect();
            return [".sheet", ".result"].some((part) => {
              const element = scene.querySelector(part);
              if (!element || getComputedStyle(element).opacity === "0") return false;
              return hit(row, element.getBoundingClientRect());
            });
          });
        });
        expect(overlaps).toEqual([]);
      });
    }
  }
});
