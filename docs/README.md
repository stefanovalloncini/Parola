# Documentation

## Using Parola

[The guide](guide/README.md) explains the app one task at a time, from the first transcript to what to do when something goes wrong. It is also on [the website](https://parola.stefanovalloncini.com/guide/).

- [How accurate the models are](accuracy.md), measured on public recordings
- [Parola in an organization](deployment.md): what a managed configuration can set and switch off

## Building on it

- [The `parola` command](cli.md): transcribe, record and read the library from a terminal
- [The MCP server](mcp.md): Claude, Codex, Cursor and other programs
- [`parola://` links](links.md): open a part of the app or start a recording
- [Webhooks](webhooks.md): the JSON Parola posts for a finished transcript
- [The bridge](test-bridge.md): the commands a running app takes from other programs

## Changing it

Start with [CONTRIBUTING.md](../CONTRIBUTING.md), which covers setup, tests and pull requests.

- [Architecture](architecture.md): the package, the apps, and what goes where
- [Adding a feature or a setting](adding-a-feature.md), step by step
- [Speech engines](engines.md): what each can do, and adding a model folder of your own
- [The bridge](test-bridge.md), which the scenario tests drive the app with
- [Versioning](versioning.md) and [releasing](../RELEASING.md)
- [The website](../site/README.md)

To correct the guide, edit its page in [`guide/`](guide): the website builds from the same files.
