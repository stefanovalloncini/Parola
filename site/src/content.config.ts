import { glob } from "astro/loaders";
import { defineCollection } from "astro:content";

/** The guide as it is on GitHub: English in docs/guide, another language in a folder of its own inside it. */
const guide = defineCollection({
  loader: glob({
    base: "../docs/guide",
    pattern: "**/*.md",
    generateId: ({ entry }) => entry.replace(/\.md$/, ""),
  }),
});

export const collections = { guide };
