# Parola website

The marketing site for Parola. Astro, TypeScript and plain CSS, built to static files.

## Work on it

```sh
pnpm install
pnpm dev
```

`pnpm gate` runs everything a commit needs: type check, lint, formatting,
the build and the Playwright tests.

## Assets

- `src/assets/shots/` holds captures of the real app, 1180 × 760 pt at 2x, named
  `<view>-light.png` and `<view>-dark.png`. `src/assets/shots/it/` has the ones taken with the app
  running in Italian; the Italian page falls back to the English capture when there is none.
  The `iphone-<view>-<scheme>.png` files are the iPhone app's whole screen, 1320 × 2868 px.
- `src/assets/film/` holds the film of the app's window at the top of the page, 2360 × 1520 px:
  `app-light` and `app-dark`, each in H.264 (`.mp4`) and AV1 (`.av1.mp4`), with the Italian ones in
  `it/`. A film loops without a cut and starts on the capture `transcript-<scheme>.png`, so take
  both again together. `src/scripts/film.ts` fetches one whole, because the host serves no byte ranges.
- The home page takes its build commands from the repository's `README.md` and What's new from
  `CHANGELOG.md` when it is built. The build stops if either no longer has the part it reads
  (`src/data/project.ts`).
- The app's icon comes from `ParolaApp/ParolaApp/Resources/Assets.xcassets/AppIcon.appiconset/`.
- `pnpm brand` redraws `public/favicon.svg` and `public/apple-touch-icon.png` from the icon's bar
  geometry in `src/data/brand.ts`.
- The marks of the AI services come from Simple Icons (CC0) and Lobe Icons (MIT), and the sparkle from
  Phosphor (MIT). They belong to their owners and only name products Parola works with.
- `pnpm og` renders `public/og.png` and `public/og-it.png` from `/og-card` and `/it/og-card`
  while `pnpm dev` is running.

## The guide

`/guide/` is made from the Markdown files in `docs/guide/`, so a page reads the same on GitHub.

- `docs/guide/README.md` is the list of pages. Its headings and links are the menu beside each page and the order of
  "Next". A page it doesn't list stops the build.
- A link to another file of the repository leads to GitHub, one to another page of the guide stays on the website. A link
  to a file or a heading that isn't there stops the build.
- A picture is a capture from `src/assets/shots/`, linked as `../../site/src/assets/shots/<view>-light.png` with a text
  that says what is on it. The website shows the dark one with it when there is one. Captures are at 2x, so one of a
  sheet or a panel is drawn at its own size.
- An Italian page goes in `docs/guide/it/` under the same file name, with `docs/guide/it/README.md` as its list. It gets
  its address under `/it/guide/` by itself, and pages that aren't translated yet stay linked in English.

## Languages

English is served at `/` and Italian at `/it/`. Components pick their strings with
`translator(Astro.currentLocale)` from `src/i18n`, so both languages sit next to each other in
the same file. The build moves the Italian 404 page to `it/404.html`, where Cloudflare looks for it.

## Deploy

A push to `main` that changes the site, the guide, `README.md` or `CHANGELOG.md` deploys it once `pnpm gate` passes on
GitHub (`.github/workflows/site.yml`). The job signs in with the secret `CLOUDFLARE_API_TOKEN` of the `website`
environment. To deploy again without a change, start the workflow by hand on `main`.

The build in `dist/` is plain static files, which `wrangler.jsonc` serves from Cloudflare. By hand:

```sh
SITE_URL=https://parola.stefanovalloncini.com pnpm build
npx wrangler@4 deploy
```

`wrangler.jsonc` attaches the Worker to `parola.stefanovalloncini.com` as a custom domain. Search
engines may list the site. For a copy they should leave alone, build with `NOINDEX=1`: every page gets `noindex` and
`robots.txt` disallows everything.

Set `SITE_URL` to the real domain so canonical links and the social card use absolute URLs. The sitemap and
the `Sitemap:` line in `robots.txt` are only generated when it is set.
