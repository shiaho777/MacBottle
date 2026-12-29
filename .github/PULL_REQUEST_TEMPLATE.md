<!--
Thanks for contributing to MacBottle.
https://github.com/shiaho777/MacBottle

Pick the section that matches your change and delete the others.

- Games: updating MacBottleKit/Sources/MacBottleKit/Games/catalog.json
- Code / Docs: Swift, docs, workflows, delivery process
-->

## Summary

<!-- What user-visible outcome does this change deliver? Why? -->

## Issue

Fixes #

<!-- Or: Closes # -->
<!-- Full URL welcome: https://github.com/shiaho777/MacBottle/issues/N -->
<!--
Issue closes on *merge* via Fixes/Closes — not when the PR opens, not while CI is red.
Bot/catalog PRs (for example recipe index regeneration) may omit Fixes.
-->

---

## Game catalog

- Game title, version and publisher link
- Windows ZIP URL and relative EXE path
- Tested Mac, macOS, Wine engine and offline result

### Checklist

- [ ] The publisher offers this standalone game publicly without requiring a store account.
- [ ] The ZIP size, SHA-256 and entry point match the uploaded catalog data.
- [ ] The cover has a matching digest, attribution and permission for redistribution.
- [ ] I incremented the catalog revision and followed [the game catalog guide](../docs/GAME_CATALOG.md).
- [ ] No game files, credentials or expiring links are included.
- [ ] I described any untested steps and confirmed the required checks.

---

## Code / Docs

<!-- Fill this out if your PR changes Swift code, documentation, or workflows. -->

### What does this change do?

<!-- Short summary. -->

### Why?

<!-- Link the Issue above. Prefer Fixes #N so it closes on merge. -->

### Test plan

- [ ] `swift test` passes locally (from `MacBottleKit/`)
- [ ] The app builds in Xcode without new SwiftLint violations
- [ ] I have added tests for new non-trivial logic, or explained why not
- [ ] Required CI is green before merge
  - Code: `xcodebuild Debug`, `MacBottleKit tests`, and `SwiftLint` when Swift changes
  - Games: `RecipeLint` for the catalog, imports and legacy settings
  - Docs-only: Build may be skipped by path filters; still wait for any checks that did run

### Notes for reviewers

<!-- Optional: risk, rollout, screenshots, follow-ups -->
