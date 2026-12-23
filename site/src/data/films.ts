import type { Locale } from "../i18n";

const files = import.meta.glob<string>("../assets/film/**/*.mp4", {
  eager: true,
  query: "?url",
  import: "default",
});

export interface Film {
  av1: string;
  h264: string;
}

export interface Films {
  light: Film;
  dark: Film;
}

function find(locale: Locale, name: string): string {
  const url = files[`../assets/film/${locale === "it" ? "it/" : ""}${name}.mp4`];
  if (!url) throw new Error(`Missing film ${locale} ${name}`);
  return url;
}

/** The film of the app for a page, in both appearances. */
export function filmsFor(locale: Locale): Films {
  const film = (scheme: string) => ({
    av1: find(locale, `app-${scheme}.av1`),
    h264: find(locale, `app-${scheme}`),
  });
  return { light: film("light"), dark: film("dark") };
}
