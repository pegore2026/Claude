# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

This repository contains a single shell script (`Claude.sh`) that bootstraps and wraps Claude Code for use with Arista's internal AI proxy (`https://ai-proxy.infra.corp.arista.io/`).

## Running

```bash
./Claude.sh [args...]          # Run Claude with proxy setup and auto-update
./Claude.sh --update [args...] # Force update check before running
./Claude.sh --no-update [args...] # Skip update check
USE_NPM=1 ./Claude.sh [args...] # Use npm-based install instead of native installer
```

The `--update` and `--no-update` flags are consumed by the script and not passed through to `claude`.

## Architecture

`Claude.sh` is a sequential bootstrap script that runs these steps before delegating to `claude`:

1. **AI proxy key** — Ensures `~/.ai-proxy-api-key` exists (prompts securely if missing; get key from `https://go/aikeys`)
2. **API key helper** — Ensures `~/.claude/api-key-helper.sh` is an executable script that cats the proxy key file
3. **Claude settings** — Configures `~/.claude/settings.json` with `apiKeyHelper` and `includeCoAuthoredBy: false` using `jq`
4. **Update logic** — Checks `~/.claude-code-last-update-check` (8-hour interval); installs or updates Claude via native installer or npm (controlled by `use_npm` env var); prefers native installer and will uninstall npm-installed claude if found at `/opt/homebrew/bin/claude`
5. **Environment setup** — Unsets `CLAUDE_CODE_USE_VERTEX`, `ANTHROPIC_VERTEX_PROJECT_ID`, `ANTHROPIC_API_KEY`, then exports proxy URL, default Opus model, and disables experimental betas
6. **Exec** — `exec claude "$@"` with cleaned args

## Dependencies

- `bash` (with `set -e -u -o pipefail`)
- `python3` (used inline for masked password input via `termios`)
- `jq` (required for reading/writing `~/.claude/settings.json`)
- `curl` (for native installer downloads)

## Key Files Managed

| File | Purpose |
|------|---------|
| `~/.ai-proxy-api-key` | Stores the AI proxy API key (mode 600) |
| `~/.claude/api-key-helper.sh` | Executable helper that outputs the key; set as `apiKeyHelper` in settings |
| `~/.claude/settings.json` | Claude settings; backed up before modification |
| `~/.claude-code-last-update-check` | Timestamp file for 8-hour update throttle |

## Install Channel

The native installer channel (`latest` vs `stable`) is read from `autoUpdatesChannel` in `~/.claude/settings.json`. Defaults to `stable`.
