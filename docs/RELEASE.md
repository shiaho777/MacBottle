# Releasing MacBottle

[Release workflow](../.github/workflows/Release.yml) · [Published builds](https://github.com/shiaho777/MacBottle/releases) · [Local builds](../README.md#build-from-source) · [Engine distribution](ENGINE_DISTRIBUTION.md)

A version in the Xcode project, a Git tag and a downloadable app are separate milestones. Point users to a release only after verifying that it contains **MacBottle.zip**. GitHub's automatic source archives contain the project sources.

## Before tagging

1. Check the intended commit on `main` and its required CI results. Match `MARKETING_VERSION` in the [Xcode project](../MacBottle.xcodeproj/project.pbxproj) to the planned version.
2. Review changes since the previous public app release. Describe user-visible changes, migration steps, known issues and the actual signing and notarization status.
3. Check the signing configuration below. Publishing a source tag alone does not confirm the build or the availability of an engine archive.

## Build and publish

A `v*` tag triggers the Release workflow. Use `v<semver>` for releases and keep published tags immutable. For a manual publish run, select the intended tag as the workflow ref.

| Configuration | Result |
| --- | --- |
| No Developer ID certificate | An unsigned build for testing. Label it accordingly. |
| Developer ID certificate, password and team ID | A Developer ID–signed app with a secure timestamp. |
| Signing plus notarization credentials | The workflow submits the ZIP, staples the app, repackages it and recalculates the checksum. |

The workflow uploads `MacBottle.zip` and `MacBottle.zip.sha256`. If a job fails, inspect the failed step and the release attachments before announcing the release.

### Repository secrets

| Secret | Purpose |
| --- | --- |
| `DEVELOPER_ID_CERTIFICATE` | Base64-encoded Developer ID Application certificate and private key in a P12 file |
| `DEVELOPER_ID_PASSWORD` | P12 password |
| `APPLE_TEAM_ID` | Developer team ID for signing and notarization |
| `APPLE_ID` | Account for notarization |
| `APPLE_APP_PASSWORD` | App-specific password for notarization |

The [engine manifest workflow](../.github/workflows/EngineManifest.yml) uses a separate `ENGINE_SIGNING_KEY`. Updating [game listings](GAME_CATALOG.md#maintaining-the-game-catalog) uses the catalog revision and does not require a new application release.

## Verify the published package

Use GitHub CLI from the checkout. The commands below check the latest published app release. To verify a specific release, set `tag` to its published tag instead. A fresh directory keeps older files out of the comparison.

```sh
tag="$(gh release view --json tagName --jq .tagName)"
gh release view "$tag" --json tagName,isDraft,isPrerelease,assets,url
release_dir="$(mktemp -d)"
gh release download "$tag" --dir "$release_dir" \
  --pattern MacBottle.zip --pattern MacBottle.zip.sha256
(cd "$release_dir" && shasum -a 256 -c MacBottle.zip.sha256)
```

For a public build, check that the release is visible, the attachments match and the checksum succeeds. For a notarized build, also test the published download on a clean Mac with Gatekeeper enabled. Open the app, complete Wine setup, add a game and relaunch it offline. Record which steps were tested.

## Check the update path

`AppUpdateChecker` reads the [latest GitHub release](https://api.github.com/repos/shiaho777/MacBottle/releases/latest) and compares its tag with `CFBundleShortVersionString`. It accepts an optional `v` followed by one to three numeric parts. It ignores suffixes after `-` or `+`, so mark preview builds as prereleases on GitHub.

From an older build, use **MacBottle → Check for Updates...**. A newer stable release should open the correct release page when the user accepts. The user downloads and replaces the app. With automatic checks enabled, MacBottle also checks quietly at launch. Verify that the current build does not offer itself as an update.
