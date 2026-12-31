---
name: greenflagged-deps
description: Check npm dependencies against the Greenflagged registry before installing or changing them.
---

# greenflagged-deps

Check every npm dependency against the greenflagged registry before installing it. Use during planning and again before any `npm install` / `npm i` / `pnpm add` / `yarn add` invocation that introduces or upgrades a dependency.

The registry covers npm today. PyPI support is planned ([greenflagged/registry#486](https://gitlab.com/greenflagged/registry/-/issues/486)).

If you installed the Greenflagged plugin for Claude Code or Google Antigravity, its hook pauses the first named install of each package once per session, so the package can be checked first. A session idle for more than a day may see the pause again.

**Tool names.** This file calls the MCP tools by their short names (`audit_manifest`, `check_package`, …). The full name depends on how the server was added. Added with `claude mcp add greenflagged`, it is `mcp__greenflagged__audit_manifest`. Added by the Claude Code plugin, it is `mcp__plugin_greenflagged_greenflagged__audit_manifest`. In Google Antigravity the plugin's server is `greenflagged_greenflagged`, so call `call_mcp_tool` with that `ServerName` and `audit_manifest` as the `ToolName`.

**Is this file cut short?** Google Antigravity loads only its first 24,000 bytes (`agy` 1.6.7, 2026-12-31). The sections on `request_package`, `check_request` and `resolve_dep_tree` come after that. If you cannot see "When to reach for `resolve_dep_tree` instead", open this skill's `SKILL.md` with your file-reading tool and read the rest.

## When to use

Trigger this skill before you:
- Run `npm install <package>` (or pnpm/yarn equivalent) for the first time in a session.
- Add or modify entries under `dependencies` / `devDependencies` / `peerDependencies` in `package.json`.
- Bump a constraint in `package.json` (e.g. `^1.4.0` → `^2.0.0`).

Skip it for purely internal version bumps that don't change which packages are referenced.

## What it does

Calls the `audit_manifest` MCP tool with the project's manifest dependencies. The tool returns, per package, whether the requested constraint already resolves to a greenflagged version, whether the package is known but unreviewed, whether the package is unknown to the registry, or whether the constraint is rejected.

## Workflow

1. Read the project's `package.json`. Collect the `dependencies` (and optionally `devDependencies`) block as a `{name: constraint}` map.
2. Call `audit_manifest` with that map.
3. For each entry in the response, branch on `status`:
   - `greenflagged_with_overrides` — proceed only after adding `served_with_overrides.overrides` to `package.json` `overrides`, with the user's agreement. See "What does `greenflagged_with_overrides` mean?" below.
   - `greenflagged` — proceed. If the entry carries `package_advice`, read it first and tell the user what it recommends. If the answer carries `dependency_guidance` with `checked: true`, the install fails as published: see "What does `dependency_guidance` mean?" below before you write anything. The `version` field tells you which version to install. If `version` differs from the requested constraint, the entry also carries `proposed_constraint`. That value is the exact reviewed version to write, never a range[^1]. Suggest the constraint edit to the user before writing `package.json`. If `version` is `null`, Greenflagged recommends none, and `proposal_omitted`, when present, says why. `deprecated_only` means every greenflagged version is deprecated upstream. `prerelease_only` means every greenflagged version that is not deprecated is a prerelease. Do not pin `latest_greenflagged` as a recommendation; ask the user. A `proposed_constraint` entry may also carry `requested` (`{version, status, reason}`), which says what the registry knows about the version the constraint asked for, so you can tell the user why it moved. `requested` is present on a `proposed_constraint` entry when the lookup succeeded. Absent means the registry could not say; treat it as unknown and keep the guard. `requested.status` is `rejected`, `pending`, `uninstallable` or `not_imported`. For an exact pin, `not_imported` here means the registry knows the package but holds no row it can report for that version. For a range, it means no in-range non-servable row exists, though out-of-range non-servable rows may. An `audit_manifest` entry with `status` `not_imported` differs: the registry has no package of that name. `check_package` can still answer `not_imported` for a known package when it holds no row for that version. `audit_manifest` never sets entry `status` to `uninstallable`. `requested` never changes entry `status`. For an exact pin, `requested.version` is the version the registry holds, or the normalised pin when `not_imported`. For a range, it is the highest in-range version the registry holds in a non-servable state, not what npm would install, and null when there is none. `check_package` on `requested.version` is authoritative: it may give a different `reason.kind`, `scope` or `detail`, and it reports an override-served `uninstallable` version as `greenflagged_with_overrides`.
   - `rejected` — stop. The `reason` object explains why; surface it to the user and don't try to override.
   - `pending` — the package is in the registry but no version is approved yet. Decide with the user: wait, or use `request_package` to bump priority.
   - `not_imported` — the registry hasn't seen this package, but it may exist on npm. Call `request_package` to import it.
   - `not_in_upstream` — npm itself has no such package (typo, deleted, internal). Flag for a human; `request_package` would no-op.

`check_package` can also answer `uninstallable` (issue #443), and `audit_manifest` reports it as `requested.status`. The version was never judged itself. A runtime dependency it declares has no greenflagged version in the declared range, so the registry will not serve it. It is **not** `rejected`. `reason` is `{kind: "uninstallable", detail, scope: "version"}`, and `detail` names the blocker, e.g. `depends on axios@^0.21.1; every version in that range is rejected`. The envelope adds `blockers` (`[{package, range}]`; `range` is null when the declared text is not a plain registry range) and, when a fix exists, `suggested_fix` (`{version?, basis}`). `basis="same_package_newer"` names the highest newer greenflagged version of the same package, in its own major or else the nearest higher major that has one, whose direct runtime dependencies resolve today. `basis="curated_remediation"` has no `version` and comes with a `remediation` array. We check one level of dependencies only; transitive ones are not re-checked. No suggestion has been tested against your code.
4. Only proceed with the install once every entry is `greenflagged` (and matches the requested version). That covers direct dependencies only. To check the rest of the tree first, make one `resolve_dep_tree` call with the whole `package.json`; see "What does `dependencies_below_direct` mean?" below.

`audit_manifest` does NOT call npm per-entry — the manifest is capped at 500 entries and per-entry packument probes don't scale. Names not in the registry surface as `not_imported`. Use `check_package` to discriminate `not_imported` vs `not_in_upstream` on individual packages.

## Canonical response shape

Answer envelope (`check_package`, `audit_manifest` per-entry). `resolve_dep_tree` bucket entries have their own shape, described under its buckets below:

```
{
  "schema_version":     5,
  "name":               <package name>,
  "version":            <best greenflagged version, or null>,
  "status":             "greenflagged" | "greenflagged_with_overrides" | "rejected" | "pending" | "uninstallable" | "not_imported" | "not_in_upstream",
  "latest_greenflagged": <highest approved version overall, or null>,
  "reason":             <{kind, detail, scope} object or null>
}
```

Every key is always present (null when not applicable) so you can branch on `status` without defensive existence checks.

### Which version replaces a rejected one?

The tools and the npm install 404 share one rule: **nearest major first**. It has three steps:

1. The highest greenflagged version in the rejected version's major that is above it.
2. When that major has none, the highest greenflagged version in the nearest higher major that has one.
3. When no major above has one, the overall latest greenflagged version. That is a downgrade.

No step names a prerelease or a version its maintainer deprecated, and none names a version below a known OSV fix on the rejected version. The cases listed under "Where does the rule differ?" below are the exceptions to both.

"Major" follows npm's caret: below 1.0.0 the minor counts as the major, so rejected `0.21.1` moves to `0.21.4`, not `0.30.0`, and below 0.1.0 the patch does.

Examples:

- `express@4.19.2` is rejected, and `4.22.3` and `5.3.0` are greenflagged, so the replacement is `4.22.3`.
- `mongoose@5.13.23` has no greenflagged 5.x above it, and `6.13.15`, `7.8.17` and `9.13.6` are greenflagged, so it gets `6.13.15`, the nearest major, not `9.13.6`.

Where each tool uses it:

- `check_package` on a rejected version may carry `suggested_version`, the replacement the install 404 names. Use it, not `latest_greenflagged`. Beside it are `selection_basis` and, sometimes, `clears_osv_fix`. All three are omitted when nothing is suggestable.
- `audit_manifest` uses the rule for `proposed_constraint` when a constraint misses. For an exact pin the pin is the rejected version. For a range it is the highest rejected version the range admits; a range that admits none gets the overall latest (`highest_available`). Beside `proposed_constraint` sit `selection_basis` and, sometimes, `clears_osv_fix`.
- `dependency_guidance` uses it for an `upgrade` pin, choosing among the versions above the declared range. Its blocker entry carries `selection_basis` and, sometimes, `clears_osv_fix`.
- An uninstallable version's `suggested_fix` and `suggested_parent_upgrades` use steps 1 and 2 among the versions whose direct dependencies resolve.
- `resolve_dep_tree` uses it for `closest_greenflagged_version` on `policy_blocks`, and so for `suggested_manifest_changes` and the override pins.

#### Where does the rule differ?

- `resolve_dep_tree`'s `incompatible_greenflagged` skips step 2. It can also name a pending version or a prerelease (see `above_highest_rejected` below).
- The packument's `blocked_versions[].suggested` does not know OSV fixes, so it can name a version below one. The install 404 and `check_package` know them, so for such a version they name a different replacement, or none.
- `audit_manifest` knows the fix unless its fix lookup fails. Then an exact pin's `proposed_constraint` can sit below the fix.
- A `dependency_guidance` `upgrade` pin sits below the fix when every greenflagged version above the declared range does. Dropping the pin would lose the only way out, so it is kept, without `clears_osv_fix`.
- An uninstallable version's `suggested_fix` does not know OSV fixes on the uninstallable version, so it can name a version below one.

`selection_basis` says how a suggested version was chosen. It is an open list: a new value needs no `schema_version` bump. Treat an unknown value as a suggestion whose basis you do not know, and compare majors yourself before applying it. Today's values:

- `same_major_latest` — the highest greenflagged version in the rejected version's major (below 1.0.0, its minor), above it.
- `nearest_major_latest` — the rejected version's major has nothing greenflagged above it, so this is the highest greenflagged version in the nearest higher major that has one. It crosses a major, by as few majors as possible.
- `latest_fallback` — nothing greenflagged qualifies above the rejected version in any major, so this is the overall latest, a downgrade. Before `schema_version` 5 it meant "the highest version below the rejected one". From `schema_version` 5 until #808 it also covered a jump to the newest major while a closer major was greenflagged. That case is now `nearest_major_latest`, with no `schema_version` bump.
- `highest_available` — the highest version we hold, with no rejected version to be nearest to. A higher rejected version may still sit above it.
- `above_highest_rejected` — `incompatible_greenflagged` only. The highest version in the major of the package's highest rejected version, above it. That rejected version may be outside your range, so the pick can cross a major from what you asked for. This bucket skips step 2, because its pivot is not a version you asked for.
- `pending_exact_pin` — the exact version you pinned, echoed back because it is awaiting review. An identity, not a recommendation.

`clears_osv_fix: true` sits beside `selection_basis` when the pick is at or above the first fixed version of a known advisory on the rejected version, in that fixed version's major. A pick in a later major is not claimed to clear it, because one fixed version says nothing about another major's own affected range. Absent means not known, not "does not clear". `incompatible_greenflagged` entries never carry it.

`schema_version` is in four shapes: the `check_package` envelope, each `audit_manifest` entry, the `request_package` envelope and the `check_request` answer. A `resolve_dep_tree` response carries `schema_version` once, at the top level. An `audit_manifest` response has no top-level key, so an empty manifest returns `{}`. `search_packages` returns a bare list of names. `audit_lockfile` numbers its own `schema_version` separately. Adding an optional key never bumps it. A new or changed `status` value, or a changed meaning for a key, bumps it. Envelopes without `schema_version` predate `greenflagged_with_overrides`. Version 2 (#592): `proposed_constraint` and `suggested_manifest_changes[].to` are exact versions, and `audit_manifest`'s `version: null` means no recommendation, and `proposal_omitted`, when present, names why. Version 3 (#482): `resolve_dep_tree` takes an optional `ecosystem` and answers a top-level `status` of `disabled` or `unsupported_ecosystem` for `pypi`; npm responses are unchanged. Version 4 (#726): `request_package` takes an optional `ecosystem` and may answer `disabled`, `unsupported_ecosystem` or `refused`. No tool answers `disabled` any more. One number serves every tool, so it moves for all of them; npm answers are unchanged. Version 5 (#796): every tool names a replacement for a rejected version by the rule in "Which version replaces a rejected one?" above. #808 later added the nearest-major step without a bump, because `selection_basis` is an open list from version 5 on. `selection_basis` changed in version 5: `nearest_above`, `osv_nearest_above` and `major_distance_fallback` are retired, `latest_fallback` has a new meaning, and whether a pick clears an OSV fix moved to its own key, `clears_osv_fix`.

`request_package` answers one of `already_greenflagged | already_greenflagged_with_overrides | queued | already_queued | rejected | not_in_upstream | unsupported_ecosystem | refused`.

### What does `greenflagged_with_overrides` mean?

The version's code was reviewed and approved, and the registry serves it. But a runtime dependency it declares is blocked, so **the install succeeds only when your `package.json` `overrides` contains `served_with_overrides.overrides`**. The rule is the same on every tool:

- `status` always describes the named version's serving verdict. For a package-level `check_package`, that is the version named in `version`.
- `served_with_overrides` is present only on this status. It is the packument's entry for the version: `{reason, reviewed_by, verify_runtime, blockers, overrides}`. `reason` is null.
- `request_package` answers `already_greenflagged_with_overrides` with the same key. `check_request` called with that `version` answers `ready: true` and adds `served_with_overrides`: with a version, `ready` means "the registry serves it", not "installable as published". Without a version, `ready` stays the coarse "any approved version exists" signal.
- `resolve_dep_tree` buckets describe the tree as published. The published manifest lacks the overrides, so an override-served entry stays in `uninstallable_blocks`, with this status, `reason: null` and `served_with_overrides`. That key is its fix: `suggested_manifest_changes`, `suggested_overrides`, `suggested_parent_upgrades` and `omitted_overrides` say nothing about it.
- `audit_manifest` answers this status only for a name with no approved version. A name with an approved version outside your range still answers `greenflagged` with `proposed_constraint`, even when `check_package` would call an in-range version `greenflagged_with_overrides`. That is deliberate: the constraint bump needs no overrides.
- Never apply an entry with `verify_runtime: true` silently. It holds a swap or a cross-major pin; ask the user and run the tests.

If you match `status` by prefix (`startsWith("greenflagged")`) and install without the overrides, the install fails safe for a client that resolves every dependency against this registry. npm asks for the blocked dependency, which has no greenflagged version in range, and that fetch 404s. No unreviewed code is served. A mixed-registry client (scoped registries, or a lockfile resolved upstream) can fetch the blocker from npmjs.org instead. That is the same exposure the registry accepted when it began serving these versions (#452).

### What does `package_advice` mean?

A person at Greenflagged can write advice about a package, such as "drop this polyfill and use WebCrypto". `check_package` and each `audit_manifest` entry carry it as `package_advice` on a `greenflagged` answer that names a version:

```json
[{"relation": "replaced_by", "target": null, "target_status": null, "nearest_greenflagged_version": null,
  "override_snippet": null, "refs": ["https://github.com/soatok/elliptic-to-noble/issues/3"],
  "disposition": "recommended", "instructions": "Remove the Node crypto polyfill and use WebCrypto.",
  "trigger_reason": null}]
```

- It is advice, not a verdict. `status` stays `greenflagged`, and the version is served as before.
- The blocks are the ones `remediation` carries on a refused answer. `remediation` never appears on a `greenflagged` answer.
- Blocks are ordered by `disposition`: `recommended`, then `optional`, then `discouraged`. A `discouraged` block names something not to do.
- `target` is the replacement package. A block with a target appears only while that target is greenflagged, so `target_status` is `greenflagged`. `target: null` means the advice names no replacement; follow `instructions`.
- Greenflagged checks `target`, not packages that `instructions` mention. Call `check_package` on any package you take from the text.
- `override_snippet` is an optional `package.json` fragment. `refs` lists the sources. `trigger_reason` says what prompted the advice. `nearest_greenflagged_version` is always null here.
- An absent key means there is no advice to show: none is written for this version, or its `target` is not greenflagged now, or the lookup failed. Most packages have none. npm only.

**Which comes first?** Read `package_advice` before `dependency_guidance`. When it holds a `recommended` block, tell the user that advice first. The `overrides` in `dependency_guidance` are then the fallback, and `dependency_guidance` says so with `overrides_are_fallback: true`. Changing the user's code or dependencies on this advice needs their agreement.

### What does `dependency_guidance` mean?

A `greenflagged` answer can still fail `npm install`. The version's own code is greenflagged, but a runtime dependency it declares may resolve only to versions the registry rejected. `check_package` and each `audit_manifest` entry then carry `dependency_guidance`:

```json
{"checked": true,
 "detail": "depends on elliptic@^6.6.1; every version in that range is rejected (of the versions the registry holds)",
 "verify_runtime": true,
 "blockers": [{"kind": "swap", "package": "elliptic", "range": "^6.6.1", "replacement": "@soatok/elliptic-to-noble",
               "replacement_version": "9999.0.0", "relation": "shimmed_by", "basis": "curated_remediation", "blocked_by": "rejected",
               "instructions": "The shim breaks browser ECDH on secp256k1. Test every curve you use.",
               "refs": ["https://github.com/soatok/elliptic-to-noble/issues/3"]}],
 "unresolved": [],
 "overrides": {"elliptic": "npm:@soatok/elliptic-to-noble@9999.0.0"}}
```

- It is advice, not a verdict. `status` stays `greenflagged`.
- `blockers` lists the blocked dependencies that have a way out: an `upgrade` (a greenflagged version above the range) or a curated `swap`, installed as an `npm:` alias. Each entry has the same keys as a `served_with_overrides` blocker, plus `blocked_by`.
- A `swap` entry may also carry `instructions` and `refs` from the curated swap. They say what can break and where that was reported. Read them, and show them to the user, before you propose the swap. Each is absent when the curator wrote none. An `upgrade` entry never has them.
- `overrides_are_fallback: true` means the same answer carries `recommended` advice in `package_advice`. Try that first. `detail` then opens by saying so. The key is absent otherwise, and also when `overrides` is empty.
- `overrides` is the npm `overrides` map that gets past them. Add it to `package.json` only with the user's agreement.
- Never apply a `verify_runtime: true` entry silently. It holds a swap or a cross-major upgrade, which can install and still break at run time. Ask the user, and run the tests.
- `unresolved` (`[{package, range, blocked_by}]`) lists blocked dependencies with no registry fix. Tell the user. The exception: when `way_out_lookup_failed` is `true`, the registry could not look up the fixes, so `unresolved` does not mean none exists.
- `{"checked": false, "reason": ...}` means the registry did not check (`too_large`, `error`, `timeout`, or a value added later). Say so; do not read it as clean.
- An absent key means the registry checked and found no blocked dependency among the version's direct runtime dependencies that use a plain range. Aliased dependencies (`npm:other@^1`) and transitive dependencies are not checked; `resolve_dep_tree` covers the tree.
- `blocked_by` is an open list. Today its only value is `rejected`: every version in the range that the registry holds is rejected. A new value needs no `schema_version` bump. Treat an unknown value as blocking.
- It never appears together with `served_with_overrides`.

### What does `dependencies_below_direct` mean?

`audit_manifest` looks one level down: at the direct runtime dependencies of each version it answers with. It checks nothing below them, so an audit where every entry is `greenflagged` can still fail to install. Every `greenflagged` entry with a `version` says so:

```json
{"checked": false, "next_step": "resolve_dep_tree"}
```

- It means not checked. Never read it as clean, and tell the user if you stop there.
- Make one `resolve_dep_tree` call with the whole `package.json`. Do not call it once per entry.
- That call has two limits. On a very large tree it stops at 5000 tree nodes and answers `truncated=true`. The rest was not checked, so call it again with fewer entries. It also follows only 10 levels below the direct dependencies, and does not say when it stops there.
- By default that call queues an import for each gap it finds. Pass `autoRequest=false` to queue no imports. It may queue AI reviews either way.
- An absent key says nothing. It never means "checked". `check_package` looks no deeper and does not carry the key.
- `next_step` is advice for you to read. Do not branch on its value; it can change without a `schema_version` bump.

`reason.kind` is one of `cve | license | deprecated | governance | superseded`.
`reason.scope` is one of `version | major | all`.

## Example response shape

```json
{
  "lodash": {
    "name": "lodash",
    "version": "4.17.21",
    "status": "greenflagged",
    "latest_greenflagged": "4.17.21",
    "reason": null,
    "dependencies_below_direct": {"checked": false, "next_step": "resolve_dep_tree"}
  },
  "react": {
    "name": "react",
    "version": "18.2.0",
    "status": "greenflagged",
    "latest_greenflagged": "18.2.0",
    "reason": null,
    "proposed_constraint": "18.2.0",
    "requested": {
      "version": "19.0.0",
      "status": "pending",
      "reason": null
    },
    "dependencies_below_direct": {"checked": false, "next_step": "resolve_dep_tree"}
  },
  "some-internal-pkg": {
    "name": "some-internal-pkg",
    "version": null,
    "status": "pending",
    "latest_greenflagged": null,
    "reason": null
  },
  "novel-typo-pkg": {
    "name": "novel-typo-pkg",
    "version": null,
    "status": "not_imported",
    "latest_greenflagged": null,
    "reason": null
  },
  "wsdep": {
    "name": "wsdep",
    "version": null,
    "status": "rejected",
    "latest_greenflagged": null,
    "reason": {"kind": "governance", "detail": "unparseable constraint", "scope": "version"}
  }
}
```

## request_package envelope

`request_package` is forward-looking — it does not return `latest_greenflagged`. Shape:

```
{
  "schema_version": 5,
  "name":   <package name>,
  "version": <requested version, or null>,
  "status": "already_greenflagged" | "already_greenflagged_with_overrides" | "queued" | "already_queued" | "rejected" | "not_in_upstream" | "unsupported_ecosystem" | "refused",
  "reason": <{kind, detail, scope} object or null>
}
```

For npm, `already_queued` means a `package_import` job for this name is already in-flight — poll `check_request`. `not_in_upstream` short-circuits when npm has no such version (the request would have been a no-op).

### Requesting a PyPI project

Pass `ecosystem: "pypi"` to request a PyPI release. Spell it exactly: anything other than `npm` or `pypi` (including `PyPI`) answers `unsupported_ecosystem` and requests nothing. With no `ecosystem`, the name is an npm name, as before. A PyPI request is never looked up as npm.

- `refused` — the registry would not queue it. Either your team needs PyPI requests turned on and your token or sign-in must belong to that team (`NO_ORG`, `NOT_GRANTED`), or the queue is full or busy and you can retry (`QUEUE_FULL`, `BUSY`).
- `queued` / `already_queued` — the release is queued for import. `reason.kind` is `pypi_human_review`: a person reviews every PyPI release before pip or uv can install it.
- `not_in_upstream` — the name is not a valid PyPI project name, or the version is not a valid PEP 440 version.

On `refused`, `reason` carries two more keys. `reason.code` is a machine code from an open list: today `NO_ORG`, `NOT_GRANTED`, `QUEUE_FULL` and `BUSY`. A new code can appear without a `schema_version` bump, so treat an unknown one as a refusal. `reason.retryable` is true for `QUEUE_FULL` and `BUSY` only: try again later. `reason.detail` is prose for a person; do not parse it.

After a PyPI `queued`, do not call `check_request`: it answers about the npm package of that name.

## check_request envelope

`check_request` is the queue-state snapshot — intentionally distinct from the read envelope because it answers a fleet-level question ("what's the queue depth for this in-flight import?") rather than a per-version verdict:

```
{
  "schema_version": 5,
  "name":   <package name>,
  "ready":  true | false,
  "approved": <count>,
  "pending":  <count>,
  "served_with_overrides": <entry, only when the named version is greenflagged_with_overrides>,
  "queue_depth": <int, when pending>0>,
  "queue_depth_release": <int>,
  "queue_depth_non_current": <int>
}
```

## Notes

- `audit_manifest` never imports, approves or rejects anything. It has one side effect: for a package that answers `pending`, it may queue an AI review of one version waiting on review and mark that version as requested. A later audit can then answer differently.
- The status values are stable; new statuses may be added but existing ones won't change meaning.
- Cap your input at 500 entries per call; larger payloads are rejected with an error.

## When to reach for `resolve_dep_tree` instead

`audit_manifest` only inspects the direct deps in `package.json`. If you need to understand transitive coverage in one round trip — and fast-path-queue every gap, which it does by default — call `resolve_dep_tree` instead.

**`resolve_dep_tree` is never read-only.** What it writes depends on `autoRequest`, which defaults to `true`:

- **`true`:** it queues an import for every `greenflagged_gaps` entry. It also queues a scan, or moves a queued one forward, for up to 50 exact pins that the registry holds and has not scanned.
- **`false`:** it does neither of those.
- **Either value:** for a package it reports as `pending`, or a gap whose `candidate_version` the registry already holds, it may queue an AI review of one version waiting on review and mark that version as requested. For an `uninstallable` version it may queue an AI review or a rescan. A later call can then answer differently.

`resolve_dep_tree` is npm-only. `ecosystem: "pypi"` answers a top-level `status` of `unsupported_ecosystem` and walks nothing. For Python, audit the `uv.lock` with `audit_lockfile`.

`resolve_dep_tree` takes the **raw `package.json` body** (not a pre-flattened map), walks the direct deps plus the runtime and required peer dependencies of each greenflagged version it reaches, and returns six buckets. **The tree is installable as published iff `greenflagged_gaps`, `policy_blocks`, `incompatible_greenflagged`, `unresolvable_transitives`, and `uninstallable_blocks` are all empty.**

Empty buckets do not cover what the walk left out. It leaves these out without an entry and without setting `truncated`:

- anything more than 10 levels below the direct dependencies;
- a dependency whose range is not a semver range, such as `workspace:*`, `file:` or a git URL, and everything below it;
- a dependency of a reached package on a package the registry has never imported. Your own manifest's entry for such a package is reported in `greenflagged_gaps`;
- the `optionalDependencies` of a reached package, unless its `dependencies` lists the same name. npm skips an optional package it cannot install. Your own manifest's `optionalDependencies` are walked.

How it treats the peers of each package it reaches, direct or transitive:

- **A required peer** is walked and reported like a runtime dependency.
- **An optional peer** (`peerDependenciesMeta.<name>.optional: true`) is not walked, because npm does not install it. If your manifest or another package requires the same package, that range is still checked.
- **A peer your own dependency already satisfies** adds no second version. "Satisfies" is checked against the version chosen for your manifest's range, with your `overrides` applied. If no greenflagged version fits your own range, the peer is checked on its own.
- **A peer we hold no `peerDependenciesMeta` for** counts as required. If the package does mark that peer optional, an entry for it is a false report, because npm does not install the peer.

- `needed_overrides` — at least one greenflagged version exists AND the highest one satisfies the requested range. Each entry has `package`, `requested_range`, `status="greenflagged"`, `closest_greenflagged_version`, `proposed_constraint` (the exact closest greenflagged version), `reason=null`, `parent_chain`. Treat like an out-of-range entry in `audit_manifest` — propose the constraint edit and ask before writing it. Effectively empty in normal operation (the BFS resolves in-range approved directly without classifying); kept as a structural slot.
- `greenflagged_gaps` — zero greenflagged versions exist for the package AND either the package is unknown or a non-rejected version sits in range. Each entry has `package`, `requested_range`, `status="not_imported"`, `candidate_version` (highest registered version of any non-rejected status that's in range, nullable), `reason=null`, `parent_chain`. Queueable via `request_package` — or let `resolve_dep_tree` do it for you: `autoRequest` defaults to `true`, returning `queued_import_job_id` on every gap. Two `reason` values mark an EXACT pin the mirror doesn't have yet, where `candidate_version` is the pinned version itself and `autoRequest` boosts that exact version: `exact-prerelease-pin` (e.g. `1.2.3-beta.1`) and `exact-pin-not-imported` (its stable sibling, e.g. `5.9.999`). Those two entries also carry an `upstream` key — `"present"` (we confirmed upstream npm publishes the pin) or `"unverified"` (the upstream check didn't complete: timeout, rate limit, or the per-request probe budget ran out — re-resolve re-checks). An `unverified` gap is still queueable, but the import may fail if the version turns out not to exist upstream.
- `policy_blocks` — the highest in-range version is `rejected`, or every version of the package is `rejected`. Each entry has `package`, `requested_range`, `status="rejected"`, `rejected_version`, `reason`, `parent_chain`, and optionally `closest_greenflagged_version` with its `selection_basis` (the replacement for `rejected_version` by the nearest-major-first rule above, never below a known OSV fix, when one exists — feeds `suggested_manifest_changes`). Fires **before** the approved-out-of-range incompatible case so a rejected in-range version isn't silently shadowed by an out-of-range approved hint. Stop and escalate to a human (unless `suggested_manifest_changes` already covers the gap mechanically); don't try to override on your own. The matching `omitted_overrides` entry may hold options to offer the human. The `reason` object describes `rejected_version` itself (issue #796): `reason={kind, detail, scope, rule, source, disposition, author, reason, fix_version_hint?}`.
  - `kind` and `detail` are what `check_package` returns for that version. `scope` matches `check_package` in the normal case. For a `cve` reject the two tools compute it separately, so they can differ at the edges (#810). `kind` is `cve | license | deprecated | superseded | governance`: `cve` names an OSV/GHSA/CVE advisory driver, `license` a license-policy reject, and `governance` a plain review reject or one with no known driver. A `cve` `detail` starts with the advisory id. `scope` is `all`, `major` or `version` for a `cve` reject, and `version` otherwise.
  - `rule`, `source`, `disposition`, `author` and `reason` come from the same reject driver, and are null when it has none. `disposition` is `"reject"` when a reviewer (human or AI) recorded the reject in `accepted_risks`. `author` is then `"AI (ai review #<id> on <version>)"` or the bare reviewer name. `reason` is the reviewer's free-form rationale. `fix_version_hint` is best-effort, from `reason` when it contains `fixed in X.Y.Z` (case-insensitive), and absent otherwise.
  - Other rules may be active against the package too (e.g. OSV + license), so don't treat the visible rule as the only block.
- `unresolvable_transitives` — an exact pinned version the registry doesn't mirror AND upstream npm returned a 404 for at resolve time. `npm install` would currently fail with `ETARGET`, and **importing cannot help until upstream publishes it** — overwhelmingly a private/internal scoped package that was never published publicly. Each entry has `package`, `requested_range` (as written in the manifest), `version` (the normalized pin), `status="not_in_upstream"`, `reason="not-published-upstream"`, `guidance` (the remediation text — read it), `parent_chain`. `status` and `version` are **version-scoped**: they describe the pinned version, not the package, so `check_package(<name>)` can legitimately answer `greenflagged` for the same name. `autoRequest` never touches this bucket (an import can only fail), and it never feeds `suggested_overrides` / `suggested_manifest_changes` — the `guidance` field is the remediation surface. Escalate, or choose a parent version that doesn't pin it. The verdict is **as of this resolve**: upstream can publish later (and our own packument lag can briefly 404 a just-published version), so a re-resolve re-checks.
- `uninstallable_blocks` (issue #443) — an in-range version exists, but a runtime dependency it declares has no greenflagged version in range, and no in-range version is still in review. Each entry has `package`, `requested_range`, `status="uninstallable"`, `uninstallable_version`, `reason` (`{kind: "uninstallable", detail, scope}`), `blockers` (`[{package, range}]`), `guidance`, `parent_chain`. An exact pin to an uninstallable version lands here too. A rejected in-range version still goes to `policy_blocks` first. When the registry serves the version with install overrides, the entry says `status="greenflagged_with_overrides"`, sets `reason` to null and adds `served_with_overrides`; adding its `overrides` to your manifest makes it install, and the synthesized fix fields offer nothing else for it. Otherwise the registry will not serve the uninstallable version, and the fixes are, in order of preference: a `suggested_parent_upgrades` entry, a `suggested_manifest_changes` entry (direct deps), then a gated `suggested_overrides` pin (`caveat.type="uninstallable_in_range"`).
- `incompatible_greenflagged` — the registry knows about this package (approved or pending versions exist) but no non-rejected version satisfies the requested range. Each entry has `package`, `requested_range`, `status="greenflagged"` (or `"pending"` if no approved version exists), `closest_greenflagged_version` (approved-or-pending, never rejected; with `selection_basis` `above_highest_rejected` or `highest_available`), `reason=null`, `parent_chain`. No `proposed_constraint` — the bucket's whole point is to avoid suggesting a range edit that won't satisfy the request. `autoRequest` queues no import for this bucket (it wouldn't change which existing versions are in range). It does queue a scan for an exact pin that has not been scanned yet. Surface to a human: the in-range version they want hasn't been imported, or the highest known version is too old for their declared range.

Alongside the buckets, `resolve_dep_tree` returns four synthesized fields derived from the *actionable* ones (`unresolvable_transitives` is excluded by construction — it has no mechanical fix to synthesize):

- `suggested_parent_upgrades` (issue #443) — **the preferred fix.** Each entry is `{package, from_version, to_version, blocked_dependency, blocked_range, compatibility, how, parent_chain}`. `package` is the parent that declares the blocked range (the last name in the blocked entry's `parent_chain`). `to_version` is the highest newer greenflagged version of that parent, in the nearest major that has one, whose direct runtime dependencies resolve, and whose range for `blocked_dependency` admits a greenflagged version. `how="manifest"` means the parent is a direct dependency: edit its constraint. `how="override"` means the parent is itself transitive, so the upgrade is an override pin — it may cross a major (`compatibility="cross_major"`), and we have not checked its compatibility with your code. `parent_chain` here is the parent's own chain. Parent upgrades are never gated and never appear in `suggested_overrides`.

- `suggested_overrides` — a list of `{key, version, caveat}` entries the agent can paste into the npm `overrides` map. `key` is either a bare package name (`"lodash"` — pin globally regardless of parent) or parent-scoped (`"parent>pkg"` — pin only when reached via `parent`, npm's documented syntax for conflict resolution). `version` is an exact `X.Y.Z` string — never caret/tilde — so the pin won't drift to an unvetted patch later[^1]. `caveat` is always present as `{type, message}` and explains why the pin is non-trivial:
  - `caveat.type="out_of_range_only"` — sourced from `incompatible_greenflagged` with `status="greenflagged"`. The closest greenflagged version sits outside the requested range; the registry has nothing in-range to offer. Informational; paste after confirming with the user.
  - `caveat.type="in_range_rejected"` — sourced from `policy_blocks` with a paired out-of-range approved version. The in-range version is rejected (security signal) and the pin intentionally jumps past the rejection to a known-greenflagged version outside the range. Stop and discuss with the user before pasting — bypassing a policy block is a security-relevant action.
  - `caveat.type="uninstallable_in_range"` (issue #443) — sourced from a transitive `uninstallable_blocks` entry. The pin jumps to a newer version of the same package whose own dependencies resolve.

  A fourth type, `replaces_package`, never appears here. It exists only on an `omitted_overrides` entry's `curated_swaps`, described below.

  Every entry also carries `compatibility`: `same_major`, or `cross_major` (0.x to 1.x counts, and so does 0.2 to 0.3). **A `cross_major` pin is only offered alongside a `suggested_parent_upgrades` entry for the same parent, never by itself.** Without one it moves to `omitted_overrides`. A direct dependency has no parent to upgrade, so a cross-major pin on one is always omitted. Nothing here has been tested against your code.
  Empty when there's nothing to pin.
- `suggested_manifest_changes` — paste-and-go remediation map for direct-dep `policy_blocks` where a clean greenflagged version exists outside the requested range. Each entry is keyed by package name with shape `{from: <requestedRange>, to: "<replacement>", reason: "policy_block_in_requested_range", closest_greenflagged_version: <version>, selection_basis, clears_osv_fix?}`. `<replacement>` is picked by the nearest-major-first rule above. Suggests setting the manifest constraint to that exact version (e.g. `^1.0.0` → `2.0.0`) so the agent can move past the rejected in-range version instead of escalating to a human. A `nearest_major_latest` entry crosses a major, and a `latest_fallback` entry moves down: compare `from` and `to` before you apply it. Transitive policy_blocks DO NOT land here (the constraint lives in the parent package's `package.json`, outside the user's reach). Pre-release versions are filtered out — the bump target is always a stable major. When an entry lands here, the corresponding `omitted_overrides` row is suppressed (one signal per remediation path).
- `omitted_overrides` — sibling list of `{package, reason, ...}` entries explaining what was intentionally NOT included in either suggested-* field and why. Seven reasons today:
  - `reason="pending"` (sourced from `incompatible_greenflagged` with `status="pending"`) — closest known version isn't greenflagged yet. Carries `closest_greenflagged_version`. Wait for the version to land, or poll `check_request` (npm only; after a PyPI `queued`, do not call it).
  - `reason="policy_block"` (sourced from `policy_blocks` NOT covered by `suggested_manifest_changes`) — an in-range version is rejected. Carries `rejected_version` plus `reason_detail` (the bucket entry's `reason` object, same shape as above). When a paired override pin was emitted (issue #106), the entry additionally carries `suggested_override` — the full `{key, version, caveat}` map for the pin — so you can round-trip from the security signal to the mechanical fix without rescanning the suggested list. The `suggested_override` is a "here's the pin if the user accepts the risk" hint, not an auto-paste. When a curated replacement for the package exists, the entry also carries `curated_swaps`, described next. Always take the rejection to the user. If the entry has `suggested_override` or `curated_swaps`, offer them as options. If it has neither, escalate with the rejection alone.
    - `curated_swaps` — a list. Take the first element: `{kind: "swap", replacement, relation, basis, disposition, override_snippet, verify_runtime: true, caveat, instructions?, refs?}`. `override_snippet` holds the `overrides` to add to `package.json`. It installs `replacement`, a **different package**, under the blocked package's name, and `caveat.type="replaces_package"` marks that. It is never an automatic fix, because the install can succeed and the code still break at run time. Show the user `instructions` and `refs`, get their agreement, then run the project's tests. When the blocked package is also a direct dependency, npm refuses a top-level override that differs from the direct entry (`EOVERRIDE`). `caveat.message` then says what to edit instead. An absent key means there is no swap to show. Either no curated edge offers a safe override that puts a replacement under this name, or a lookup failed. An override is not safe when no greenflagged version of the replacement matches the version it names. Other curated advice may still be in the `policy_blocks` entry's `remediation`.
    - `parent_advice` — read it before `curated_swaps`. Each element is `{package, version, package_advice}`, for a package in the `parent_chain` that has `recommended` advice. `package_advice` holds only the `recommended` blocks; `check_package` on that version also returns the others. Following the advice can remove the need for the blocked package. It appears only beside `curated_swaps`, so its absence does not mean a parent has no advice; ask `check_package` about the parent.
    - `curated_swaps_are_fallback: true` — present exactly when `parent_advice` is. Offer the parent's advice first and the swap second.

    ```json
    {"package": "elliptic", "reason": "policy_block", "rejected_version": "6.6.1", "reason_detail": {"kind": "cve", "...": "..."},
     "parent_advice": [{"package": "crypto-browserify", "version": "3.12.1",
                        "package_advice": [{"relation": "replaced_by", "target": null, "disposition": "recommended",
                                            "instructions": "Remove the Node crypto polyfill and use WebCrypto.", "...": "..."}]}],
     "curated_swaps": [{"kind": "swap", "replacement": "@soatok/elliptic-to-noble", "relation": "shimmed_by",
                        "basis": "curated_remediation", "disposition": "recommended",
                        "override_snippet": {"overrides": {"elliptic": "npm:@soatok/elliptic-to-noble@9999.0.0"}},
                        "verify_runtime": true, "caveat": {"type": "replaces_package", "message": "..."},
                        "instructions": "The shim breaks browser ECDH on secp256k1. Test every curve you use."}],
     "curated_swaps_are_fallback": true}
    ```
  - `reason="prerelease_only"` (sourced from `incompatible_greenflagged` with `status="greenflagged"`) — the closest greenflagged version is a **pre-release**, so no suggestion was produced: `resolve_dep_tree` never proposes moving a consumer onto an unstable line (issue #105). Carries `closest_greenflagged_version` so you can surface the prerelease to the user and let *them* opt in by hand. **Wire-token note:** this reason was `out_of_range_only` between issues #126 and #105. The token `out_of_range_only` still exists, unchanged, in two unrelated places — `suggested_overrides[].caveat.type` and `suggested_manifest_changes[].reason` — where it means "the requested range doesn't intersect any greenflagged version" and says nothing about prereleases. Don't conflate them.
  - `reason="no-mirrored-version-in-range"` (sourced from `greenflagged_gaps`) — the registry mirrors the package but has no approved version at all, so neither pin path can fire. Carries `closest_greenflagged_version` when one is known. The gap is still queueable — an import may fetch an in-range version.
  - `reason="cross_major_without_parent_upgrade"` (issue #443) — a pin would cross a major and no parent upgrade goes with it. Carries `version`, `caveat` (the type), `parent_chain`, `compatibility`. Escalate; do not paste it as an override.
  - `reason="parent_upgrade_not_computed"` (issue #443) — the same, except we never looked the parent upgrade up, because the per-call lookup cap was spent. The response then carries `parent_upgrades_truncated: true`. Re-resolve a narrower slice of the manifest.
  - `reason="uninstallable"` (issue #443) — an `uninstallable_blocks` entry with no fix at all. Carries `uninstallable_version`. Escalate.

`suggested_manifest_changes` has a third `reason`, `uninstallable_in_requested_range` (issue #443), for a direct dependency whose in-range version is uninstallable. `to` is `<the package's own newer version>`, exact with no caret, and the entry carries `compatibility`.

[^1]: Exact pins can hold over the long term even if the version is later unpublished from upstream npm — the greenflagged registry keeps the tarball, so a pinned version stays installable.

If `truncated=true` shows up in the response, the walk hit the 5000-node bound — re-run on a narrower slice of the manifest.

### Worked example

Input (truncated):

```json
{
  "name": "my-app",
  "dependencies": {
    "lodash": "^4.17.0",
    "react": "^19.0.0",
    "internal-utils": "^2.0.0",
    "abandoned-pkg": "^1.0.0",
    "flat-cache-like": "^4.0.0"
  }
}
```

Sample call (TypeScript-ish pseudo):

```ts
const result = await mcp.callTool("resolve_dep_tree", {
  packageJson: readFileSync("package.json", "utf8"),
  autoRequest: true, // the default
});
```

Sample response:

```json
{
  "needed_overrides": [
    {
      "package": "react",
      "requested_range": "^19.0.0",
      "status": "greenflagged",
      "closest_greenflagged_version": "18.2.0",
      "proposed_constraint": "18.2.0",
      "reason": null,
      "parent_chain": []
    }
  ],
  "greenflagged_gaps": [
    {
      "package": "internal-utils",
      "requested_range": "^2.0.0",
      "status": "not_imported",
      "candidate_version": null,
      "reason": null,
      "parent_chain": [],
      "queued_import_job_id": 4421
    }
  ],
  "policy_blocks": [
    {
      "package": "abandoned-pkg",
      "requested_range": "^1.0.0",
      "status": "rejected",
      "rejected_version": "1.5.0",
      "reason": {
        "kind": "cve",
        "detail": "GHSA-848j-6mx2-7j84 — Confirmed supply-chain compromise (GHSA-848j-6mx2-7j84); fixed in 2.0.0",
        "scope": "major",
        "rule": "osv:GHSA-848j-6mx2-7j84",
        "source": "osv",
        "disposition": "reject",
        "author": "AI (ai review #42 on 1.5.0)",
        "reason": "Confirmed supply-chain compromise (GHSA-848j-6mx2-7j84); fixed in 2.0.0",
        "fix_version_hint": "2.0.0"
      },
      "parent_chain": [],
      "closest_greenflagged_version": "2.0.0"
    },
    {
      "package": "flat-cache-like",
      "requested_range": "^4.0.0",
      "status": "rejected",
      "rejected_version": "4.0.1",
      "reason": {"kind": "governance", "detail": "Risk score: 45. Findings: 1 high (+25)", "scope": "version", "rule": null, "source": null, "disposition": null, "author": null, "reason": null},
      "parent_chain": ["some-transitive-parent"]
    }
  ],
  "incompatible_greenflagged": [
    {
      "package": "lodash",
      "requested_range": "^4.17.0",
      "status": "greenflagged",
      "closest_greenflagged_version": "3.10.1",
      "reason": null,
      "parent_chain": []
    }
  ],
  "suggested_overrides": [
    {
      "key": "lodash",
      "version": "3.10.1",
      "caveat": {
        "type": "out_of_range_only",
        "message": "No greenflagged version satisfies the requested range; this pin uses a known-greenflagged version outside the range."
      },
      "compatibility": "cross_major"
    },
    {
      "key": "flat-cache-like",
      "version": "6.1.21",
      "caveat": {
        "type": "in_range_rejected",
        "message": "The in-range version is rejected (see policy_blocks); this pin uses a greenflagged version outside the requested range."
      },
      "compatibility": "cross_major"
    }
  ],
  "suggested_manifest_changes": {
    "abandoned-pkg": {
      "from": "^1.0.0",
      "to": "2.0.0",
      "reason": "policy_block_in_requested_range",
      "closest_greenflagged_version": "2.0.0"
    }
  },
  "omitted_overrides": [
    {
      "package": "flat-cache-like",
      "reason": "policy_block",
      "rejected_version": "4.0.1",
      "reason_detail": {"kind": "governance", "scope": "version"},
      "suggested_override": {
        "key": "flat-cache-like",
        "version": "6.1.21",
        "caveat": {
          "type": "in_range_rejected",
          "message": "The in-range version is rejected (see policy_blocks); this pin uses a greenflagged version outside the requested range."
        }
      }
    }
  ]
}
```

Note: both pins cross a major (`^4.17.0` to 3.10.1, and 4.x to 6.x). A cross-major pin is offered only beside a `suggested_parent_upgrades` entry for its parent (issue #443); that list is left out of this example for brevity.

Note: `abandoned-pkg` would have shown up in `omitted_overrides` with `reason="policy_block"` in prior versions of the response. Now that `suggested_manifest_changes` covers it (a clean greenflagged 2.0.0 exists above the rejected 1.5.0), the omitted entry is suppressed — the agent has a single, mechanical remediation path to follow instead of an escalation.

Workflow:
1. Apply each `needed_overrides` proposal (ask the user before editing `package.json`).
2. Wait for each `greenflagged_gaps` import to complete — poll `check_request` against the `package` name. `check_request` answers about npm only; after a PyPI `request_package` `queued`, do not call it.
3. Apply each `suggested_manifest_changes` entry — paste the `to` value into the matching `dependencies` constraint in `package.json` (ask the user before editing). The `to` value follows the nearest-major rule above, so it crosses as few majors as the greenflagged versions allow.
4. Bring any *remaining* `policy_blocks` entries to a human — these are the cases `suggested_manifest_changes` did NOT cover (transitive blocks, blocks with no greenflagged version above the range). The bucket entry's `reason` object carries the reviewer's rationale when present.
5. Surface each `incompatible_greenflagged` entry to a human — the registry knows the package but not in the requested range. A range edit would help (compare `requested_range` vs. `closest_greenflagged_version`), but `autoRequest` won't import these (queuing an import doesn't change which existing versions are in range).
6. Read each `suggested_overrides` entry's `caveat.type` before pasting:
   - `out_of_range_only` is informational — confirm with the user, then paste `{key: version}` into the `overrides` block.
   - `in_range_rejected` bypasses a policy block — stop and discuss with the user. The pin works mechanically, but the in-range version was rejected for a reason; the human must accept the risk before you paste.
   - `uninstallable_in_range` moves past an uninstallable version. Prefer the matching `suggested_parent_upgrades` entry when there is one.
   - `compatibility="cross_major"` means the pin crosses a major. Apply the parent upgrade first; paste the pin only if the user accepts a cross-major move.
   Walk the user through any `omitted_overrides` entries: `reason="pending"` means wait or poll, `reason="policy_block"` means a security signal the human must weigh in on (offer the entry's `parent_advice` first and its `curated_swaps` second, when present), `reason="prerelease_only"` means the only greenflagged version is a pre-release and the user must decide whether to opt in (never paste it silently), and `reason="no-mirrored-version-in-range"` means nothing is approved yet and the queued import is the thing to wait on. When an omitted policy_block entry carries `suggested_override`, that's the paired pin — same caveat rules apply.

