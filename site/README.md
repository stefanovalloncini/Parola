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
- The karaoke card reads the app's own demo clip from
  `ParolaApp/ParolaApp/Resources/Introduction/`, so a new recording there shows up here too.
- The waveform and nib in the header, the hero and the close are drawn from `src/data/horizon.ts`,
  the icon's geometry on its full-bleed 1024 grid.
- `pnpm brand` redraws `public/favicon.svg` and `public/apple-touch-icon.png` from the icon's bar
  geometry in `src/data/brand.ts`.
- The icons are Phosphor glyphs (MIT) and brand marks from Simple Icons (CC0) and Lobe Icons (MIT);
  the marks belong to their owners and only name products Parola works with.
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

`wrangler.jsonc` attaches the Worker to `parola.stefanovalloncini.com` as a custom domain. Build with `NOINDEX=1`
to keep search engines out (every page gets `noindex` and `robots.txt` disallows everything) while the repository
and its releases are still private.

Set `SITE_URL` to the real domain so canonical links and the social card use absolute URLs. The sitemap and
the `Sitemap:` line in `robots.txt` are only generated when it is set.
