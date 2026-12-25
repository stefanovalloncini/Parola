import { existsSync } from "node:fs";
import { getCollection, type CollectionEntry } from "astro:content";
import { pathFor, type Locale } from "../i18n";
import { links } from "./links";
import { shotNamed, type Shot } from "./shots";
import { technical } from "./technical";

type Entry = CollectionEntry<"guide">;

const contents = "README";
const folder = "docs/guide/";
const website = "https://parola.stefanovalloncini.com/";

const fileOf = (id: string) => `${technical.includes(id) ? "docs/" : folder}${id}.md`;

/** The page made from a file of the repository, when the website has one. */
function idFrom(path: string): string | undefined {
  if (!path.endsWith(".md")) return undefined;
  if (path.startsWith(folder)) return path.slice(folder.length, -".md".length);
  return technical.find((id) => path === fileOf(id));
}

/** A line of the guide's list of pages, which docs/guide/README.md holds. */
export interface GuideLink {
  slug: string;
  title: string;
  note: string;
  href: string;
  /** False while the page is only in English. */
  translated: boolean;
}

export interface GuideGroup {
  title: string;
  pages: GuideLink[];
}

export interface GuidePicture {
  shot: Shot;
  alt: string;
}

export interface GuidePageData {
  slug: string;
  title: string;
  description: string;
  parts: (string | GuidePicture)[];
  edit: string;
  groups: GuideGroup[];
  next: GuideLink | undefined;
}

const idOf = (locale: Locale, slug: string) => (locale === "en" ? slug : `${locale}/${slug}`);

async function entries(): Promise<Map<string, Entry>> {
  return new Map((await getCollection("guide")).map((entry) => [entry.id, entry]));
}

function hrefOf(locale: Locale, slug: string): string {
  return pathFor(locale, slug === contents ? "/guide/" : `/guide/${slug}/`);
}

/** The guide's front page in a language, or the English one while there is no other. */
export async function guideHome(locale: Locale): Promise<{ href: string; locale: Locale }> {
  const own = (await entries()).has(idOf(locale, contents)) ? locale : "en";
  return { href: hrefOf(own, contents), locale: own };
}

function plain(markdown: string): string {
  return markdown
    .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
    .replace(/[*`]/g, "")
    .replace(/'/g, "’")
    .replace(/"([^"]*)"/g, "“$1”")
    .replace(/\s+/g, " ")
    .trim();
}

function groupsIn(body: string, locale: Locale, all: Map<string, Entry>): GuideGroup[] {
  const groups = body.split(/^## /m).slice(1);
  return groups.map((group) => ({
    title: group.split("\n")[0]?.trim() ?? "",
    pages: [...group.matchAll(/^- \[(.+?)\]\((?:\.\.\/)*([\w-]+)\.md\): (.+)$/gm)].map(
      ([, title = "", slug = "", note = ""]) => {
        if (!all.has(slug))
          throw new Error(`${folder}README.md lists ${slug}.md, which isn't there.`);
        const translated = all.has(idOf(locale, slug));
        return {
          slug,
          title,
          note: plain(note.charAt(0).toUpperCase() + note.slice(1)),
          href: hrefOf(translated ? locale : "en", slug),
          translated,
        };
      },
    ),
  }));
}

/** Where a link of the Markdown leads on the website: another page of the guide, or the file on GitHub. */
function resolve(href: string, from: Entry, all: Map<string, Entry>): string {
  if (href.startsWith("#")) return href;
  if (href.startsWith(website)) return `/${href.slice(website.length)}`;
  if (/^[a-z]+:/i.test(href)) return href;
  const { pathname, hash } = new URL(href, `file:///${fileOf(from.id)}`);
  const path = decodeURIComponent(pathname.slice(1));
  const problem = `${fileOf(from.id)} links to ${href}, which isn't there.`;
  const id = idFrom(path);
  if (!id) {
    if (!existsSync(`../${path}`)) throw new Error(problem);
    return `${links.repository}/blob/main/${path}${hash}`;
  }
  const target = all.get(id);
  const headings = (target?.rendered?.metadata?.["headings"] ?? []) as { slug: string }[];
  if (!target || (hash && !headings.some(({ slug }) => slug === hash.slice(1)))) {
    throw new Error(problem);
  }
  const locale: Locale = id.startsWith("it/") ? "it" : "en";
  return hrefOf(locale, locale === "en" ? id : id.slice(3)) + hash;
}

const attribute = (text: string) =>
  text
    .replace(/&quot;/g, '"')
    .replace(/&#x27;/g, "'")
    .replace(/&amp;/g, "&");

function pictureFrom(json: string, from: Entry): GuidePicture {
  const { src, alt } = JSON.parse(attribute(json)) as { src: string; alt?: string };
  const shot = shotNamed(src.replace(/^.*\/shots\//, "").replace(/-light\.png$/, ""));
  if (!shot || !alt)
    throw new Error(`${fileOf(from.id)}: ${src} needs a light capture and a text.`);
  return { shot, alt };
}

function partsOf(entry: Entry, all: Map<string, Entry>): (string | GuidePicture)[] {
  const html = (entry.rendered?.html ?? "")
    .replace(
      /href="([^"]+)"/g,
      (_, href: string) => `href="${resolve(attribute(href), entry, all)}"`,
    )
    .replaceAll(" ▸ ", "\u00a0▸ ")
    .replace(/<pre(?![^>]*tabindex)/g, '<pre tabindex="0"')
    .replace(/<table>[\s\S]*?<\/table>/g, '<div class="table">$&</div>');
  return html
    .split(/<p>\s*<img __ASTRO_IMAGE_="([^"]+)"[^>]*>\s*<\/p>/)
    .map((part, index) => (index % 2 ? pictureFrom(part, entry) : part));
}

/** Every page of the guide that is written in `locale`. */
export async function guidePages(locale: Locale): Promise<GuidePageData[]> {
  const all = await entries();
  const list = all.get(idOf(locale, contents));
  if (!list) return [];
  const groups = groupsIn(list.body ?? "", locale, all);
  const order = groups.flatMap(({ pages }) => pages);
  const own = [...all.values()].filter(({ id }) =>
    locale === "en" ? !id.includes("/") : id.startsWith(`${locale}/`),
  );
  return own.map((entry) => {
    const slug = locale === "en" ? entry.id : entry.id.slice(locale.length + 1);
    const place = order.findIndex((page) => page.slug === slug);
    if (place < 0 && slug !== contents)
      throw new Error(`${folder}README.md doesn't list ${slug}.md.`);
    const [heading = "", lead = ""] = (entry.body ?? "").trim().split(/\n{2,}/);
    return {
      slug,
      title: plain(heading.replace(/^# /, "")),
      description: plain(lead),
      parts: partsOf(entry, all),
      edit: `${links.repository}/edit/main/${fileOf(entry.id)}`,
      groups,
      next: order[place + 1],
    };
  });
}

/** The routes under /guide/: one for each page, and the list itself. */
export async function guidePaths(locale: Locale) {
  return (await guidePages(locale)).map((page) => ({
    params: { page: page.slug === contents ? undefined : page.slug },
    props: { page },
  }));
}

export async function isTranslated(slug: string): Promise<boolean> {
  return (await entries()).has(idOf("it", slug));
}
