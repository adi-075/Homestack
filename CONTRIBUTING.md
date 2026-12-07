# Contributing to Homestack

Thanks for helping! Small PRs are easiest to review.

`main` is protected: open a pull request, and CI must pass before it can merge. New to the code?
Start with [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Layout

```
agent/   Python agent (runs as the vmhost user): API, scheduler, usage tracker, `homestack` CLI, web page
app/     SwiftUI menu bar app (Swift package)
mcp/     MCP server for AI tools (one Python file, no dependencies)
host/    install.sh (checks + installs + verifies), setup-host.sh, uninstall-host.sh
docs/    Install, troubleshooting, architecture, security model, images
```

## Agent

```bash
cd agent
python3 -m venv .venv && source .venv/bin/activate
pip install -e ".[dev]"
pytest
```

Tests use a fake `limactl`, so they run on Linux too.

> **Note for the app:** use `@LocalState` instead of SwiftUI's `@State`. Newer SDKs make
> `@State` a macro whose plugin only ships with full Xcode; `@LocalState` keeps the app
> buildable with just the Command Line Tools.

## App

```bash
cd app
swift build        # or: open Package.swift in Xcode
swift run          # runs the menu bar app
```

## Ground rules

- **Security first.** New API endpoints need a reason, input checks, and a test. No
  endpoint may run arbitrary commands, upload files, or change limits or keys.
- **Never call a shell.** Pass argument lists to `subprocess`.
- **Keep it small.** No new dependencies without a good reason.
- **Plain words** in UI text and docs.

## Reporting security issues

Please use GitHub's private "Report a vulnerability" button, not a public issue. See [SECURITY.md](SECURITY.md).

## Licensing of contributions

Homestack is dual-licensed: AGPL-3.0 for everyone, plus a commercial license (see [COMMERCIAL.md](COMMERCIAL.md)).
So that this stays possible, by opening a pull request you agree that:

1. your contribution is your own work (or you have the right to submit it), and
2. it's licensed under the AGPL-3.0, **and** you give the maintainer a permanent, worldwide, royalty-free right
   to also license it under other terms, including commercial ones.

You keep the copyright to your work. If you can't agree to this (for example, your employer owns your code),
please say so in the pull request before it's merged.

