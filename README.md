# sh

A mixed collection of small shell utilities I've written over the years to make my own life easier. Some are broadly useful; plenty are niche to my own workflow. Every script has a doc, and every bash script has a test.

- Browse the catalog: [INDEX.md](INDEX.md) – rendered at <https://toolio.sh>
- Rendered docs: `https://toolio.sh/<script>.md.html` (e.g. [tsd](https://toolio.sh/tsd.md.html))
- Guide: [Fast shell startup and hot paths](guides/shell-hot-paths.md) – keep checks fresh without making every invocation wait for them
- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md) – setup, conventions, and tests
- Conventions: [CONVENTIONS.md](CONVENTIONS.md), [DOCS.md](DOCS.md), [TESTING.md](TESTING.md)

![The Toolio shell-utility catalog showing categories, runnable scripts, and concise descriptions](docs/screenshots/cover.png)

## Some picks

A few that might be worth a look before you scroll the catalog. These are mostly the ones where the script does something non-obvious or solves a recurring annoyance.

- [`prompt`](docs/prompt.md) ([script](scripts/prompt)) – sourced interactive prompt with default value and placeholder
- [`tsd`](docs/tsd.md) ([script](scripts/tsd)) – paste any number, get back a timestamp or a duration
- [`inflate`](docs/inflate.md) ([script](scripts/inflate)) – historical USD amounts adjusted for inflation
- [`pin-dns`](docs/pin-dns.md) ([script](scripts/pin-dns)) – curl wrapper that overrides DNS without touching `/etc/hosts`, and impersonates a real Chrome: full headers by default, plus TLS/JA3 fingerprint when `curl-impersonate` is installed
- [`curl-timing`](docs/curl-timing.md) ([script](scripts/curl-timing)) – time HTTP requests and compare URLs head-to-head
- [`explode`](docs/explode.md) ([script](scripts/explode)) – move a directory's contents up one level after a nested-folder unzip

## Usage

Every script is a one-liner away – no install step. Pipe it straight into bash:

    curl -fsS https://toolio.sh/tsd | bash -s -- 1800
    curl -fsS https://toolio.sh/inflate | bash -s -- 150 1970

The exceptions are [`prompt`](docs/prompt.md) and [`dbg`](docs/dbg.md), which must be sourced so they can read from (and, for `prompt`, write to) your shell. For a one-shot run without installing:

    . <(curl -fsS https://toolio.sh/prompt) name "Name: "
    . <(curl -fsS https://toolio.sh/dbg) name

## Installation

To put scripts on your `$PATH` for repeated use, pipe [`get`](docs/get.md) to bash with the names you want:

    curl -fsS https://toolio.sh/get | bash -s -- tsd pin-dns inflate

Run with no args to see what's available:

    curl -fsS https://toolio.sh/get | bash

Scripts install to `~/.local/bin` by default; override with e.g. `INSTALL_DIR=~/bin`. See [`get`](docs/get.md) for the full reference.

### Or, manually

If you'd rather not pipe to bash:

    curl -fsS https://toolio.sh/tsd -o ~/.local/bin/tsd
    chmod +x ~/.local/bin/tsd

## For coding agents

A few of these tools cover tasks where an improvised version is usually subtly wrong rather than merely longer – SPF include recursion and lookup limits, DKIM keys split across TXT chunks, base64url for PKCE, live CPI data for inflation. [`skills/toolio/SKILL.md`](skills/toolio/SKILL.md) is an agent skill that routes those tasks to the right script and otherwise defers to each script's `-h`:

    curl -fsS https://toolio.sh/get | bash -s -- --skill

`get` detects OpenCode, Claude Code, Codex, and [other supported agents](docs/get.md#installing-the-agent-skill) by their existing config directories. It also checks for the shared `~/.agents` directory. To install just one copy, set `SKILL_DIR` to the skills directory you want.

## License

You can copy, adapt, and redistribute these scripts under the [MIT License](LICENSE). Include the copyright and permission notices when sharing copies or substantial portions. The Markdown parser bundled in `render-md` also carries [third-party notices](THIRD_PARTY_NOTICES.md).

## Notes
macOS ships with an ancient (2007) version of Bash, but every script in this repo targets Bash 3.2, so they run on stock macOS without [Homebrew](https://brew.sh) or a shebang swap. The reason it's that old: Bash moved from GPLv2 to a license that demands more openness from distributors – _"GPLv3 is to Silicon Valley as garlic is to vampires"_. Without opening up their own software, Apple cannot distribute Bash 4.0+ with their OS, which is also why recent versions of macOS have `zsh` as the default interpreter/shell.  

Fun fact: `/bin/sh` is effectively a symlink to run `/bin/bash --posix` – it doesn't actually run the [Bourne shell](https://en.wikipedia.org/wiki/Bourne_shell).  
```sh
$ /bin/sh --version
GNU bash, version 3.2.57(1)-release (x86_64-apple-darwin23)
Copyright (C) 2007 Free Software Foundation, Inc.
```

## Project cover automation

Run `npm ci --prefix tools/cover`, `npm exec --prefix tools/cover -- playwright install chromium`, then `make capture-cover`. `make capture-cover ARGS="--output /tmp/toolio-cover.png"` writes a review image. The capture uses Toolio's actual public renderer for a published revision whose `INDEX.md` exactly matches the local catalog. Publish a changed catalog on a topic branch before capturing it locally. Capture fails when the source cannot be verified or the renderer is unavailable.

The cover workflow captures the Toolio catalog on Ubuntu, checks the PNG signature and size, and retains the image as an artifact. Weekly and manual refreshes run entirely on Ubuntu so they can pick up changes to the public renderer without waiting for a macOS runner.

Pushes and pull requests targeting `main` also run the shell suite on macOS when scripts, tests, documentation under `docs/`, the catalog, the Makefile, or the workflow change. If the base commit is unavailable, the suite runs. Publication requires a successful capture and any required shell tests. Only a build for the current `main` commit can publish a changed `docs/screenshots/cover.png` in an image-only commit. Pull requests never publish.

The project cover renders at 4x pixel density without changing its logical viewport. This preserves detail for enlarged previews; small text can still require zooming.
