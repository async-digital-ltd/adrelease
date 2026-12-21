# adrelease

Releases a Swift package, then the packages that depend on it, in the right order.

When you change a shared package, the packages built on it may need a release too. By hand, you update, test, tag and open a pull request for each one, in dependency order. Once a tag is public, you cannot take it back.

`adrelease` does those steps for you. AI has one say: how big the change is. Ordinary Swift code does everything that cannot be undone.

[Watch the film and read what I found](https://experiments.async-digital.com/#adrelease) or [read the case study](https://async-digital.com/case-studies/adrelease/).

## Status

This is an experiment, and it is finished. It worked, then I hardly needed it, so I stopped building it. The code is here to read, copy and change. I do not plan to fix problems or add features.

## How it works

1. **It makes the plan.** It reads every `Package.swift`, finds each package the change affects, and puts them in order.
2. **AI gives an opinion.** A model reads the change and suggests patch, minor or major. If Swift's own API checker finds a breaking change, the release is major, whatever the model says. If the checker cannot run, the result shows `wasInconclusive`, and the size is up to you.
3. **You decide.** Read the plan. Nothing goes out until you run `execute`. It does not ask you to confirm.
4. **Ordinary code does the work.** For each package, it makes a clean copy, updates the dependency, builds and tests, then commits, tags, pushes and opens a pull request. The tag goes out before the pull request opens, so a review cannot stop it. Merge each pull request afterwards. If a build or a test fails, it stops. Nothing after that package goes out.

A package with no tests is built, but there is nothing to test. A test run that prints "no tests found" counts as a pass.

Only the package you changed gets the size you chose. The packages that depend on it get a patch release. A package that has no version tag yet is released as 1.0.0. If you changed that package, skip steps 2 and 3 of "Make a release", because they need an earlier tag.

## Before you start

You need:

- macOS 14 or later
- Swift 6
- `git`, and the GitHub command line tool `gh`, signed in (check with `gh auth status`)
- a local copy of each package from github.com, all in one folder
- each copy in a folder with the same name as its repository, with one `Package.swift`

Write each dependency between your packages with `from:`. A local path or any other version rule stops the release: the plan marks it as a blocker, or stops with an error.

## Build it

```bash
git clone https://github.com/async-digital-ltd/adrelease.git
```

```bash
cd adrelease && swift build -c release
```

To use the commands below, add the program to your path:

```bash
export PATH="$PWD/.build/release:$PATH"
```

## Tell it about your packages

1. Copy `example/managed-packages.json`.
2. Put your GitHub organisation in `internalOwners`.
3. List each package in `packages`. Use the name of its repository. Include every package of yours that another one uses.
4. Set the two paths:

```bash
export ADRELEASE_CONFIG=/path/to/managed-packages.json ADRELEASE_CHECKOUT_ROOT=/path/to/your/packages
```

## See the plan

This command changes nothing. You can run it at any time.

```bash
adrelease plan --seed telemetry-kit
```

## Make a release

**Caution:** `execute` pushes tags and opens pull requests. You cannot take back a tag after someone uses it. Try it first on copies of your packages that nobody uses.

1. Merge your change to `main`. Then, in every package, check out `main` and get the latest version. The program does not do this for you. It releases `origin/main` as your computer last saw it:

```bash
git checkout main && git pull --tags
```

2. Get the facts about the change:

```bash
adrelease semver-input --seed telemetry-kit
```

3. Decide the size of the change. You can do this yourself or ask a model. Then record it:

```bash
adrelease record-decision --seed telemetry-kit --level minor --changelog "### Added" --rationale "Adds a new option" --decisions decisions.json
```

The `--changelog` text is only a record. The published text comes from the `## [Unreleased]` section of the package's `CHANGELOG.md`.

4. Read the plan again. It shows the packages and their order, but not the new version numbers. The size you chose is in `decisions.json`.
5. Make the release. Always give the decisions file. Without it, a breaking change is released as major and you are not asked:

```bash
adrelease execute --seed telemetry-kit --decisions decisions.json --ledger release-ledger.json
```

**Do not run this command again after it reports "Cascade complete".** That makes a new release, with new tags.

## If a release stops part way

1. Correct the problem and merge the correction to `main`.
2. Run `git fetch` in that package.
3. If it stopped after it pushed the release branch, delete the remote branch `release/<package>-<version>`.
4. If it made a tag but did not push it, delete the local tag.
5. Run the same command again, with the same `--ledger` file. It skips the packages it finished.

If it says the ledger is from a different plan, stop. Do not start a new ledger, because that releases the finished packages a second time. Release the remaining packages by hand.

## Use it with an AI agent

`skill/SKILL.md` is a short version of the instructions I gave the agent. It must show you the whole plan and wait for your approval. The program itself does not ask you to confirm, so keep that step if you write your own.

The program does not contact an AI model. If you give the output of `semver-input` to one, your code changes go to that provider.

## What is in the code

| Part | What it does |
|---|---|
| `AdReleaseKit` | The plan, the order and the rules. It does not run `git` or any other program. |
| `AdReleaseLive` | The only part that runs `git`, `swift` and `gh`. |
| `adrelease` | The commands you type. |

There is a second place for AI in the design: to repair code that a breaking change has broken. I never connected it. The release stops there instead.

## Licence

MIT. See [LICENSE](LICENSE).
