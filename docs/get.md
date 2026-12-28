# get

[View script](../scripts/get)

Pipeable installer for scripts from this repo. Instead of cloning or `curl`-ing scripts one at a time, pipe `get` into bash with the names you want and they land on your `$PATH`.

## Quick start

Install a few scripts:

    $ curl -fsS https://toolio.sh/get | bash -s -- tsd pin-dns inflate
    installed: tsd
    installed: pin-dns
    installed: inflate
    3 requested: 3 installed, 0 updated, 0 up to date, 0 failed

Run with no args to see the full catalog grouped by category:

    $ curl -fsS https://toolio.sh/get | bash
    Shell scripting
      prompt     Sourced interactive prompt with default value, placeholder, and Ctrl-C safety
      progress   Single-line progress bar with percentage completion
    ...

Re-running is the upgrade path. Unchanged files stay put; changed files are replaced atomically.

## Common examples

**Install everything:**

    curl -fsS https://toolio.sh/get | bash -s -- --all

**Custom install directory:**

    curl -fsS https://toolio.sh/get | INSTALL_DIR=~/bin bash -s -- tsd

**Install `get` itself so you don't have to pipe it next time:**

    curl -fsS https://toolio.sh/get | bash -s -- get
    # then later:
    get pin-dns

## Installing the agent skill

`get --skill` installs the `toolio` agent skill. It helps coding agents choose a script for tasks like SPF resolution, DKIM key extraction, and PKCE challenges. Each script's `-h` supplies the flags. Run `--skill` on its own, without script names or `--all`.

    $ get --skill
    installed: toolio -> /Users/you/.agents/skills/toolio
    installed: toolio -> /Users/you/.config/opencode/skills/toolio
    2 skill locations: 2 installed, 0 updated, 0 up to date, 0 failed

By default, `get` looks for the config directories below. It downloads the skill once and installs `skills/toolio/SKILL.md` under each existing directory, creating the `skills/toolio` subdirectory as needed. Directories linked to the same destination count once. If no config directory exists, `get` exits 2 before downloading anything.

| Agent | Config directory |
|-------|------------------|
| [OpenCode](https://opencode.ai/docs/skills/) | First existing directory among `$OPENCODE_CONFIG_DIR`, `${XDG_CONFIG_HOME:-$HOME/.config}/opencode`, and `~/.opencode` |
| Shared across compatible agents | `~/.agents` |
| Claude Code | `~/.claude` |
| Codex | `~/.codex` |
| Gemini CLI | `~/.gemini` |
| GitHub Copilot | `~/.copilot` |
| Cursor | `~/.cursor` |
| Kiro | `~/.kiro` |
| Factory | `~/.factory` |
| Pi | `~/.pi/agent` |

OpenCode normally uses `~/.config/opencode/skills`. It can also read skills from `~/.claude/skills` and `~/.agents/skills`. The native install works even when OpenCode's compatibility settings disable those paths.

To skip detection and install one shared copy, set `SKILL_DIR` to the **skills directory**. This works even if the directory doesn't exist yet.

    $ SKILL_DIR=~/.agents/skills get --skill
    installed: toolio -> /Users/you/.agents/skills/toolio
    1 skill location: 1 installed, 0 updated, 0 up to date, 0 failed

Re-run the same command to upgrade in place. If a write fails, `get` still tries the remaining locations and reports the totals.

---

## Reference

### All options

| Flag | Description |
|------|-------------|
| (no args) | Print the catalog grouped by category, exit 0 |
| `<name>...` | Install each named script |
| `-a`, `--all` | Install every script in the catalog |
| `-s`, `--skill` | Install the `toolio` agent skill instead of any script |
| `-h`, `--help` | Show help |

### Environment variables

| Name | Default | Description |
|------|---------|-------------|
| `INSTALL_DIR` | `~/.local/bin` | Directory to install scripts into |
| `SKILL_DIR` | detected | Set this to install only to `$SKILL_DIR/toolio/SKILL.md` |
| `OPENCODE_CONFIG_DIR` | unset | Prefer this OpenCode config directory if it exists |
| `XDG_CONFIG_HOME` | `~/.config` | Base directory for `opencode/skills` |

### Exit codes

| Code | Meaning |
|------|---------|
| 0 | All requested scripts or skills installed or up to date, or list printed |
| 1 | One or more installs failed due to a network error, invalid content, or a write failure |
| 2 | Argument error: unknown script, bad flag, `--all` combined with names, `--skill` combined with either, or no skill root found |
| 3 | Missing dependency: `curl` |

### Dependencies

`curl`. Also assumes `awk`, `mktemp`, `cmp`, `mv`, `chmod`, `mkdir` — all shebang-implied.

### Warnings

Re-running replaces any file whose content differs from the catalog version. If you've locally edited an installed script, back it up (e.g. via `bak`) before re-running `get`. The same applies to `--skill`: a locally edited `SKILL.md` is overwritten.
