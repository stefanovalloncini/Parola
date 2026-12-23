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

## Languages

English is served at `/` and Italian at `/it/`. Components pick their strings with
`translator(Astro.currentLocale)` from `src/i18n`, so both languages sit next to each other in
the same file. The build moves the Italian 404 page to `it/404.html`, where Cloudflare looks for it.

## Deploy

The build in `dist/` is plain static files. `wrangler.jsonc` serves it from Cloudflare:

```sh
SITE_URL=https://parola.stefanovalloncini.com pnpm build
npx wrangler@4 deploy
```

`wrangler.jsonc` attaches the Worker to `parola.stefanovalloncini.com` as a custom domain. Search
engines may list the site. For a copy they should leave alone, build with `NOINDEX=1`: every page gets `noindex` and
`robots.txt` disallows everything.

Set `SITE_URL` to the real domain so canonical links and the social card use absolute URLs. The sitemap and
the `Sitemap:` line in `robots.txt` are only generated when it is set.
