# Contributing to Gemma

Thank you for helping. Gemma is part of the [Amber](https://github.com/amberframework/amber) family. Work targets the `master` branch. Follow the [Code of Conduct](.github/CODE_OF_CONDUCT.md).

Gemma began as a fork of [Shrine.cr](https://github.com/jetrockets/shrine.cr) by JetRockets, and its license keeps their credit.

We follow [Amber’s contributor process](https://github.com/amberframework/amber/blob/v2-dev/.github/CONTRIBUTING.md). The shared workflow is coming. Until it arrives, contributors and maintainers coordinate on the issue and reviewers check the issue link by hand.

## The steps

1. **Start from an issue.** Search open and closed issues and pull requests first. If none fits, [open one](https://github.com/crimson-knight/gemma/issues/new/choose) in the shape its form asks for, and wait for a maintainer to confirm it before you write code. A typo or a broken link needs no issue.
2. **Read it all.** Read the issue, every comment on it, and its linked pull requests. If someone has claimed it, or an open pull request already fixes it, pick another issue or ask whether they want help.
3. **Coordinate on the issue.** Share your plan and wait for a maintainer to confirm who will take it. Leave a progress note if you stop.
4. **Build it small.** One issue, one branch, one pull request. Write the spec that fails first, then the change that makes it pass. [Running the checks](#running-the-checks) lists the commands.
5. **Open the pull request.** Under **Issue**, write `Closes #N` for a complete fix or `Part of #N` for a partial one. Replace `N` with the issue number. Explain any permitted exception with `No issue:` and a short reason.
6. **Review.** A fresh reviewer, a person or an agent that did not write the change, reviews every pull request, using the [pinned review criteria](#code-review). Resolve the findings and wait for passing CI and a fresh review of the latest commit before merging.

## Pins and checksums

Every dependency, tool and action is pinned to an exact version and checked against a hash. A workflow action is pinned by its full commit SHA, with the version in a comment.

## Questions

Ask in [Discord](https://discord.gg/vwvP5zakSn) or [Discussions](https://github.com/amberframework/amber/discussions). Security problems go to [private vulnerability reporting](https://github.com/crimson-knight/gemma/security/advisories/new), never to a public issue.

## Code review

Every pull request, including the maintainers' own, is reviewed by a fresh agent or person who did not write it.
The criteria are Amber's, pinned to one commit: [code review](https://github.com/amberframework/amber/blob/725fee201f1b3d78b8336db44ea36b5a20e7c077/.claude/skills/code-review/SKILL.md), [re-review](https://github.com/amberframework/amber/blob/725fee201f1b3d78b8336db44ea36b5a20e7c077/.claude/skills/re-review/SKILL.md), [pre-review](https://github.com/amberframework/amber/blob/725fee201f1b3d78b8336db44ea36b5a20e7c077/.claude/skills/pre-review/SKILL.md), the [rules](https://github.com/amberframework/amber/blob/725fee201f1b3d78b8336db44ea36b5a20e7c077/docs/contributing/review_rules.yml) and the [severity lists](https://github.com/amberframework/amber/blob/725fee201f1b3d78b8336db44ea36b5a20e7c077/.github/CONTRIBUTING.md#how-review-works).
Here the base branch is `master`, and a check that needs a file this repository lacks (MAINTAINERS.md) is N/A with that reason.
The author runs the pre-review before asking for review. After new commits, the change gets a re-review.
A review ends with `Verdict: MAJOR: <n>, MINOR: <n> (head <full SHA>)`. A pull request merges at MAJOR: 0, on the head the review names.

## Running the checks

Use the toolchain versions named in [CLAUDE.md](CLAUDE.md#build-and-test-commands). From the checkout root:

```sh
minecart install --frozen --skip-postinstall --skip-ai-docs --skip-ai-assistant
crystal-alpha spec --order random
crystal-alpha tool format --check src spec examples
ruby -e 'Dir["scripts/*_test.rb"].sort.each { |file| require File.expand_path(file) }'
```

CI runs the same specs on Linux and macOS, and the S3 specs against MinIO.

## Lint

amber-lsp is Gemma's linter. Every changed method needs a clean result. `scripts/lint_baseline.txt` holds the findings from before 0.8, and that list only gets shorter. Fetch `origin/master`, then run:

```sh
BASE=$(git rev-parse origin/master) ruby scripts/check_lint_baseline.rb
```

After you fix a listed finding, run `ruby scripts/check_lint_baseline.rb --write` and commit the shorter list.
