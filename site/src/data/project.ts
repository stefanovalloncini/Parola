import { execFileSync } from "node:child_process";
import changelog from "../../../CHANGELOG.md?raw";
import readme from "../../../README.md?raw";

function required<T>(value: T | undefined, problem: string): T {
  if (value === undefined) throw new Error(`${problem} The home page reads it in project.ts.`);
  return value;
}

/** The commands under "Build from source" in the README. */
export const buildSteps: string = required(
  /\n## Build from source\n(?:(?!\n## )[\s\S])*?\n```sh\n([\s\S]*?)\n```/.exec(readme)?.[1],
  "README.md has no ```sh block under “Build from source”.",
);

const shown = 3;
const intro = "The changes you are most likely to notice:";

function highlights(part: string): string[] {
  const list = part.split(`\n${intro}\n`)[1]?.split(/\n#/)[0] ?? "";
  return list
    .split("\n")
    .filter((line) => line.startsWith("- "))
    .map((line) =>
      line
        .slice(2)
        .replace(/\[([^\]]+)\]\([^)]+\)/g, "$1")
        .replace(/[`*]/g, ""),
    );
}

const latest = required(
  changelog.split(/^## /m).find((part) => highlights(part).length >= shown),
  `CHANGELOG.md has no version with “${intro}” and at least ${shown} lines under it.`,
);

/** The first of the changes people are most likely to notice, from the newest version that lists them. */
export const changes: string[] = highlights(latest).slice(0, shown);

function lastEdit(): string {
  const args = ["log", "-1", "--format=%cs", "--", "../CHANGELOG.md"];
  return execFileSync("git", args, { encoding: "utf8" });
}

/** That version's day: its own once it is released, the changelog's last edit until then. */
export const changedOn: string = required(
  /\d{4}-\d{2}-\d{2}/.exec(latest.split("\n")[0] ?? "")?.[0] ??
    /\d{4}-\d{2}-\d{2}/.exec(lastEdit())?.[0],
  "CHANGELOG.md has no date, neither in the version's heading nor in git.",
);
