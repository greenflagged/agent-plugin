# Greenflagged plugin for Claude Code and Google Antigravity

[Greenflagged](https://greenflagged.dev) is an npm registry that serves only
packages that passed automated security analysis and review. This plugin lets
your coding agent check a package before it installs it.

## Install in Claude Code

Inside Claude Code:

```
/plugin marketplace add greenflagged/agent-plugin
/plugin install greenflagged@greenflagged
```

Restart Claude Code, run `/mcp`, choose the Greenflagged server, and sign in
through your browser. There is no token to copy.

If you added the Greenflagged MCP server by hand before, remove it with
`claude mcp remove greenflagged`, so the agent does not see every tool twice.

## Install in Google Antigravity

In a terminal:

```sh
agy plugin install https://github.com/greenflagged/agent-plugin
```

Then start `agy`, run `/plugin`, expand **greenflagged** under **Installed**,
choose **Sign in**, and sign in through your browser. There is no token to copy.

### The Antigravity app and IDE

We have run this plugin only in the `agy` command, not in the app or the IDE.
Google's docs say that both read plugins from the folder `agy` uses, so
installing with `agy` may turn the plugin on there too.

The hook's command is a path inside the plugin folder. `agy` runs it from that
folder. Google's docs say plugin hooks run there and name no exception for the
app or IDE (read 2026-12-31), but we have not confirmed it for those two. If
either ran it from your project instead, a project with its own
`hooks/pre-install-check.sh` could run that script without asking you. Until we
have checked, do not open a project you do not trust in the app or IDE with
this plugin on.

Without the `agy` command, clone this repo into that folder:

```sh
git clone https://github.com/greenflagged/agent-plugin ~/.gemini/config/plugins/greenflagged
```

If you added the server by hand before, remove it with
`agy mcp remove greenflagged`.

Do not use `agy plugin import` for this plugin. In `agy` 1.6.7 it converts the
Claude Code hook into a bare `sh`, which can run parts of your agent's commands
before you approve them. `agy plugin install` made the same conversion before
this plugin supported Antigravity. If you may have such a copy, run
`agy plugin uninstall greenflagged` and install it as above.

## Point npm at the registry

The plugin does not change where npm installs from. npm needs its own token.
Mint one at <https://greenflagged.dev/account/tokens>, export it in your shell
profile, and add two lines to `~/.npmrc`:

```sh
export GREENFLAGGED_TOKEN=gflag_...
```

```ini
registry=https://greenflagged.dev/npm/
//greenflagged.dev/npm/:_authToken=${GREENFLAGGED_TOKEN}
```

In Antigravity, also put the `registry=` line in the project's `.npmrc`. Its
sandbox hid `~/.npmrc` from npm when we tried it (`agy` 1.6.7, 2026-12-31), so
npm fell back to npmjs.org. The line makes npm ask Greenflagged there too. A
sandboxed install still cannot work, because npm cannot read your token, so the
install has to run outside the sandbox.

Leaving the sandbox removes a protection. A package's install scripts can then
read your files, `~/.npmrc` included, and use the network. The hook does not
pause a bare `npm install`, and the `registry=` line does not cover git or
tarball URL dependencies. So before you approve such an install:

- have the agent check it with `audit_manifest` or `check_package`;
- add `--ignore-scripts`, unless a package you trust needs its scripts.

Keep the auth line in `~/.npmrc`, because pnpm ignores `${...}` in a project's
`.npmrc`. If the variable is unset, npm reports a generic `E401`.

## What's in the plugin

- **The Greenflagged tools**, such as `check_package` and `audit_manifest`.
- **The `greenflagged-deps` skill**, which tells the agent when to use them.
- **A pre-install hook.** It pauses the first install of each new package name
  once per session, so the agent checks the package first. Re-running the same
  command then goes through.

The hook is a pause, not a gate, and it makes no network calls. What blocks an
unreviewed package is npm installing from Greenflagged. The hook matches common
command shapes (`npm install x`, `npx x`, `pnpm add x` and similar), so it
misses an install hidden in a script or a variable. It also never pauses a bare
`npm install`. If you edit `package.json` by hand, ask the agent to run
`audit_manifest` first.

## CI and headless machines

A machine with no browser cannot sign in. Give it its own token from
<https://greenflagged.dev/account/tokens> and add the server by hand:

```sh
claude mcp add --transport http greenflagged https://greenflagged.dev/mcp \
  --header "Authorization: Bearer $GREENFLAGGED_TOKEN"
```

Claude Code stores that token in plain text in `~/.claude.json`. Never use
`--scope project`, and never commit an `.mcp.json` with a token in it.

## Updating

In Antigravity, run the `agy plugin install` command again, or `git pull` in the
folder you cloned.

Claude Code does not auto-update marketplaces other than Anthropic's. Update by
hand, or turn auto-update on under `/plugin` → Marketplaces:

```
/plugin marketplace update greenflagged
/plugin update greenflagged@greenflagged
```

## Where does the source live?

This repo is a mirror, written by CI from Greenflagged's private source repo.
Please report bugs and ideas in this repo's
[issues](https://github.com/greenflagged/agent-plugin/issues). Pull requests
are welcome, and a maintainer applies them in the source repo.

The hook has no dependencies, on purpose: it uses only `sh` and node's standard
library. `sh hooks/test.sh` runs its fixtures.

## License

MIT. See [LICENSE](LICENSE).
