import type { ImageMetadata } from "astro";
import type { Locale } from "../i18n";

const files = import.meta.glob<ImageMetadata>("../assets/shots/**/*.png", {
  eager: true,
  import: "default",
});

const names = [
  "transcript",
  "library",
  "summary",
  "iphone-record",
  "iphone-reading",
  "iphone-search",
] as const;

export type ShotName = (typeof names)[number];

export interface Shot {
  light: ImageMetadata;
  dark?: ImageMetadata | undefined;
}

function find(path: string): ImageMetadata | undefined {
  return files[`../assets/shots/${path}.png`];
}

function shotFor(locale: Locale, name: ShotName): Shot {
  const localized = (scheme: string) =>
    (locale === "it" ? find(`it/${name}-${scheme}`) : undefined) ?? find(`${name}-${scheme}`);
  const light = localized("light");
  if (!light) throw new Error(`Missing screenshot ${name}-light.png`);
  return { light, dark: localized("dark") };
}

/** The app captures for a page: the Italian one where it exists, the English one otherwise. */
export function shotsFor(locale: Locale): Record<ShotName, Shot> {
  return Object.fromEntries(names.map((name) => [name, shotFor(locale, name)])) as Record<
    ShotName,
    Shot
  >;
}

/** A capture by its name, for a page that names it itself, such as `library` or `it/library`. */
export function shotNamed(name: string): Shot | undefined {
  const light = find(`${name}-light`);
  return light && { light, dark: find(`${name}-dark`) };
}
