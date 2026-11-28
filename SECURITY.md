# Security policy

## Reporting a vulnerability

Please report security problems privately. Open the repository's Security tab, choose "Report a vulnerability", and describe what you found. That opens a private thread between you and the maintainer. Don't file a public issue for a vulnerability.

Include the app version, what you did, what happened, and what you expected. A proof of concept helps.

Parola has one maintainer, who answers as time allows. There is no promised response time and no bounty.

## What is in scope

- How the app handles audio recordings and transcripts, on disk and in memory.
- Stored provider API keys.
- The MCP server.
- The local test bridge.
- Webhooks.
- The update feed and how updates are verified.

Problems in a dependency belong with that project. If Parola uses the dependency in a way that makes the problem reachable, report it here as well.

## Supported versions

There is no tagged release yet. Fixes go to `main`. Once releases exist, only the latest one gets fixes.
