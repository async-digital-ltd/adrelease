---
name: adrelease
description: Release a Swift package and the packages that depend on it, in dependency order. Use when the user asks to release, cut or cascade one of the packages in managed-packages.json. The adrelease program does all the git, tagging and pull request work. The model only suggests the size of the change.
---

# adrelease

## Rules

- Never run `git`, `swift`, `gh` or a tag command yourself. Every change goes through an `adrelease` command.
- Nothing is pushed until the user approves the whole plan in step 3.
- Your only decision is the level: patch, minor or major. The changelog text comes from the `## [Unreleased]` section of each repository.

## Steps

### 1. Plan

Ask the user to confirm that the change is merged to `main`, and that every local copy is on `main` and up to date. The program does not fetch.

Run `adrelease plan --seed <id> --format json`. It changes nothing. If any package has `"propagation": "structuralRewriteRequired"`, stop and tell the user which dependency is the cause. Do not offer to continue.

### 2. Suggest a level for each seed

1. Run `adrelease semver-input --seed <id>` and read the result.
2. Choose `major` for a breaking change, `minor` for a new public feature, or `patch` for an internal change.
3. Run `adrelease record-decision --seed <id> --level <level> --changelog "<text>" --rationale "<why>" --decisions <file>`.

The program raises the level to `major` if the API checker reports a breaking change. It never lowers it. `--changelog` is only a record.

### 3. Ask for approval, and wait

Show the user:

- every package in the plan, in order
- the level and the reason for each seed (the plan does not show the new version number, so do not guess it)
- whether the program raised the level, or you went higher than the API checker asked for
- how many tags will be pushed and how many pull requests will open, and that a tag cannot be taken back

Offer three choices: approve, change a level, or cancel.

### 4. Release

Only after approval, run `adrelease execute --seed <id> --decisions <file> --ledger <file>`. Report what it prints. Never run it again after it reports "Cascade complete", because that makes a new release.

### 5. If it stops

Tell the user which package failed and why. After the problem is corrected and is on `main`, ask the user to follow "If a release stops part way" in the README. Run the same command again only when they approve it, with the same `--ledger` file. If the program says the ledger is from a different plan, stop and ask the user.
