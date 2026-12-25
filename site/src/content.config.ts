import { glob } from "astro/loaders";
import { defineCollection } from "astro:content";
import { technical } from "./data/technical";

/** The guide as it is on GitHub: English in docs/guide, another language in a folder of its own inside it, and the technical documents in docs. */
const guide = defineCollection({
  loader: glob({
    base: "../docs",
    pattern: ["guide/**/*.md", `{${technical.join(",")}}.md`],
    generateId: ({ entry }) => entry.replace(/^guide\//, "").replace(/\.md$/, ""),
  }),
});

export const collections = { guide };
