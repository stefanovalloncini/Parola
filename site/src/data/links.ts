import type { Locale } from "../i18n";

const repository = "https://github.com/stefanovalloncini/Parola";

// Set to true when the first signed build is on the Releases page.
export const released: boolean = false;

// The address on the support and privacy pages. Without one they name GitHub only.
export const contact: string = "";

export const links = {
  repository,
  releases: `${repository}/releases`,
  download: `${repository}/releases/latest`,
  buildForPhone: `${repository}/blob/main/CONTRIBUTING.md#iphone-and-ipad`,
  changelog: `${repository}/blob/main/CHANGELOG.md`,
  license: `${repository}/blob/main/LICENSE`,
  contributing: `${repository}/blob/main/CONTRIBUTING.md`,
  addingAFeature: `${repository}/blob/main/docs/adding-a-feature.md`,
  translations: `${repository}/blob/main/CONTRIBUTING.md#translations`,
  whisperKit: "https://github.com/argmaxinc/WhisperKit",
  fluidAudio: "https://github.com/FluidInference/FluidAudio",
  mcpDocs: `${repository}/blob/main/docs/mcp.md`,
  deploymentDocs: `${repository}/blob/main/docs/deployment.md`,
  issues: `${repository}/issues`,
  feedback: `${repository}/issues/new`,
} as const;

/** Where the button that gets you Parola leads: the download, or the steps on the home page until there is one. */
export const getHref: string = released ? links.download : "#build";

export const requirements: Record<Locale, string> = {
  en: `Needs macOS 26 on a Mac with Apple Silicon.${released ? "" : " There is no release to download yet."}`,
  it: `Richiede macOS 26 su un Mac con Apple Silicon.${released ? "" : " Non c’è ancora una versione da scaricare."}`,
};

export const cli = "/Applications/Parola.app/Contents/Helpers/parola";
