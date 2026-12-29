# Security Policy

## Reporting a vulnerability

Report privately through GitHub's **Security → Report a vulnerability** tab
on this repository. Do not open a public issue for a vulnerability that
could be exploited before a fix ships.

Please include the affected version, macOS version, steps to reproduce,
and whether the issue is in the app, MacBottleKit, a game import, the catalog,
legacy settings or an engine download. Remove personal paths and credentials
from logs before sharing them.

## Running games

A Wine bottle separates Windows settings and installed components. It provides no virtual machine or sandbox boundary. A Windows program can access files available to the user running MacBottle. Choose game and engine sources you trust.

The app target runs outside the App Sandbox. The distribution configuration uses the hardened runtime with `allow-unsigned-executable-memory` for Wine. The [app entitlements](MacBottle/MacBottle.entitlements) also declare Apple Events automation, camera and audio input. The [Xcode project](MacBottle.xcodeproj/project.pbxproj) supplies usage descriptions for these requests. Declaring a capability does not indicate that a particular program has used it. Local Debug builds can have different signing and runtime settings.

### Game catalog and local imports

The bundled [catalog](MacBottleKit/Sources/MacBottleKit/Games/catalog.json) describes public Windows ZIPs. A manual refresh retrieves metadata and covers from GitHub. The [catalog loader](MacBottleKit/Sources/MacBottleKit/Games/GameCatalog.swift) checks the schema and revision. The catalog has no independent signature. Anyone who can replace the catalog could also change its download URLs and digests.

For a catalog download, [GamePackage](MacBottleKit/Sources/MacBottleKit/Games/GamePackage.swift) compares the ZIP size and SHA-256 with the catalog, then checks the declared executable. Local ZIP imports use the digest to recognize repeat imports. They have no publisher digest supplied by the catalog. Both paths apply archive limits and reject symlinks, unsafe paths and duplicate names. These checks do not establish whether an executable is safe to run.

### Legacy settings

[Saved profiles](docs/RECIPE_AUTHORING.md) can influence Wine settings, registry entries and Winetricks components. They are separate from the download catalog. Existing associations appear under **Saved game settings** in the program view.

### Engine archives

The [engine manifest](docs/ENGINE_DISTRIBUTION.md) has a separate signing and verification process. The app verifies the manifest with its embedded public key. The setup assistant can also use a fallback digest compiled into the app. [EngineDownloadService](MacBottleKit/Sources/MacBottleKit/WineEngine/EngineDownloadService.swift) checks a supplied digest before accepting an archive.

Older download paths without a supplied digest record the first observed digest and require explicit acceptance of a changed archive. That first-use record cannot authenticate a publisher. A locally imported engine also requires a trusted source.

### Local game data

MacBottle has no store login or store client installer. Download history stays on the Mac. Removing a library entry keeps the files. Uninstalling an eligible extracted package moves its directory to Trash, including any saves inside. Back up those saves first. Games that share a Wine environment also share registry and runtime changes.

## Supported versions

Only the latest release on `main` is supported. Pre-release builds and
locally built Debug bundles are not.
