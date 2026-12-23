import type { Locale } from "../i18n";

const repository = "https://github.com/stefanovalloncini/Parola";

// Set to true when the first signed build is on the Releases page.
export const released: boolean = false;

export const links = {
  repository,
  releases: `${repository}/releases`,
  download: `${repository}/releases/latest`,
  buildFromSource: `${repository}#build-from-source`,
  buildForPhone: `${repository}/blob/main/CONTRIBUTING.md#iphone-and-ipad`,
  changelog: `${repository}/blob/main/CHANGELOG.md`,
  license: `${repository}/blob/main/LICENSE`,
  mcpDocs: `${repository}/blob/main/docs/mcp.md`,
  deploymentDocs: `${repository}/blob/main/docs/deployment.md`,
  issues: `${repository}/issues`,
  feedback: `${repository}/issues/new`,
} as const;

export const requirements: Record<Locale, string> = {
  en: `Needs macOS 26 on a Mac with Apple Silicon.${released ? "" : " There is no release to download yet."}`,
  it: `Richiede macOS 26 su un Mac con Apple Silicon.${released ? "" : " Non c’è ancora una versione da scaricare."}`,
};

export const cli = "/Applications/Parola.app/Contents/Helpers/parola";
