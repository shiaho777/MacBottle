<div align="center">

<img src="MacBottle/Assets.xcassets/AppIcon.appiconset/512@2x.png" width="96" alt="MacBottle" />

# MacBottle

**Play Windows games on an Apple silicon Mac with Wine.**

Bring a game folder, ZIP or EXE, or download a game from its publisher. Your library stays on your Mac. No MacBottle account or store connection required.

**English** · [简体中文](.github/docs/README_CN.md)

[Get started](#get-started) · [Add a game](#add-a-game) · [Play offline](#play-offline) · [Troubleshooting](#troubleshooting) · [Contribute](CONTRIBUTING.md)

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/discover-en-dark.jpg">
  <img src="docs/images/discover-en-light.jpg" width="100%" alt="Discover Games in MacBottle with SuperTuxKart featured, genre filters and the Add Game button">
</picture>

</div>

## Get started

You need **macOS 14 or later** and **Apple silicon**. MacBottle uses Wine to run Windows programs. You don't need to install Windows.

1. **Get the app.** [Build from source](#build-from-source) for the game library shown here. If a [release](https://github.com/shiaho777/MacBottle/releases) includes `MacBottle.zip`, you can extract it and drag `MacBottle.app` into Applications instead.
2. **Add a game.** Press **⌘O** to pick a local game or open **Discover Games**. You can use **Add to Library** and **Download Only** before installing Wine.
3. **Play for the first time.** Click the cover in **My Games**. Follow any Rosetta prompts, then download Wine or select **Import Wine engine…**. MacBottle creates a separate Windows environment for a new game by default. You can also start setup early from **MacBottle → Setup…**.

## Add a game

Choose files and publishers you trust. An environment keeps Windows settings separate, but programs can still access your files. See [how MacBottle handles downloads](SECURITY.md#game-catalog-and-local-imports).

| What you have | How to start | What to keep |
| --- | --- | --- |
| Game folder or standalone EXE | Choose **Add Game…**, select the folder or EXE, then **Add & Play**. | Keep the original folder, including data files and DLLs. MacBottle runs the EXE in place. |
| A ZIP containing a ready-to-play game | Select the ZIP, confirm the launch file and choose **Add to Library** or **Add & Play**. | MacBottle keeps the extracted files. You can delete the ZIP after a successful import. |
| An EXE or MSI installer | Select the installer, choose **Start Installation** and finish the Windows setup. If prompted, use **Choose Game EXE…**. | Keep all installer parts together until setup finishes. Launch the installed game next time. |
| No local files | In **Discover Games**, select a card, check **Project page** and **Download host**, then choose **Download Only** or **Download & Play**. | MacBottle checks the ZIP size, SHA-256 and expected EXE before adding it to **My Games**. |

**Several EXEs?** Under **Start with**, pick the main program, such as `bin/Game.exe`. Skip uninstallers and configuration tools. Hold **Option** while dropping a file on the main window to review the launch options first. If a setup EXE looks like a game, select **Run as an installer** under **Launch options**.

### Try a small download

In **Discover Games**, switch **Catalog Order** to **Smallest First**. Try *Brogue Community Edition* (about 1.8 MB) or *The Powder Toy* (about 4.1 MB). Search also understands aliases such as `DCSS` for *Dungeon Crawl Stone Soup*.

Browse [all games, download sizes and cover credits](docs/GAME_COVERS.md). The catalog and artwork ship with the app for offline browsing. **Refresh Catalog** checks GitHub for updated listings and covers. Game archives come from the listed publishers. Refreshing the catalog leaves installed copies untouched.

### Organize your library

In **My Games**, click a cover to play or the title to open **Game Details**. Change the launch file, adjust **Game Settings** or check **Run Logs**. Click a star to mark a favorite. Sort by **Recently Launched**, **Recently Added** or **Name**.

**Downloads** handles up to two transfers at a time. Keep browsing, cancel a queued or active download, or retry an interrupted transfer from the beginning. Clearing history keeps the games on disk.

## Play offline

Right-click a game in **My Games** and choose **Prepare for Offline Play**. MacBottle sets up its Wine environment and checks known dependencies according to the automatic repair setting. This step leaves the game closed. Play once while connected, then disconnect and launch again to check for any extra downloads or sign-in requirements.

MacBottle can launch a saved EXE without contacting the catalog. Individual games may still require a login, online services or extra downloads. Compatibility varies by game, engine and Mac.

MacBottle checks for app updates separately from catalog refreshes. You can turn off **Automatically check for MacBottle updates** under **Settings → General → Updates**.

## Troubleshooting

| What happened | What to do |
| --- | --- |
| A game disappeared from Discover Games | Look in **My Games**. Discover hides games already in your library. Clear the search and **Favorites** filter if needed. |
| The game moved or opens the wrong program | Right-click it in **My Games** → **Change Launch File…** → select the EXE → **Save**. This keeps the environment. Click the cover to play. |
| **Environment offline** | Reconnect the drive and reopen MacBottle, or use **Settings → Environments → Import Environment** to select the original folder containing `Metadata.plist` and `drive_c`. |
| The download does not match the catalog | Use **Refresh Catalog** and retry. If the mismatch persists, [report the game and version](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml). |
| The installer is the only EXE in a ZIP | Extract the ZIP in Finder first. Open the installer directly and keep its companion files alongside it. |
| A game won’t start | Click its title and select **Run Logs**. Use **Activity** to see processes and logs for an environment. **⌘L** opens the logs folder. Redact personal paths before sharing. |

**To free up space**, open **Settings → Storage**. **Uninstall** moves an eligible extracted folder to Trash. Back up any saves inside first. The original ZIP, environment and saves elsewhere stay in place. **Remove from Library** keeps every file and removes the entry from both My Games and Storage.

<details>
<summary><strong>Launch settings, graphics and shortcuts</strong></summary>

- **Adjust compatibility.** Click the game title and open **Game Settings**. If no environment exists yet, choose **Prepare for Offline Play** first. Manage available engines in **Settings → Wine Engine**.
- **Switch environments.** Portable games can share Windows settings and dependencies. **Create a Fresh Environment** switches just this game. **Switch Back to Previous Environment** restores access to saves in the previous environment. Installed programs stay with their virtual C drive.
- **Manage environments.** Open **Settings → Environments** to find existing bottles. Use the context menu to rename or export one. Linked environments are protected from removal and moves.
- **Compare graphics options.** The available paths depend on the game and installed components. See [renderer routing](docs/ARCHITECTURE.md#renderer-routing) for D3DMetal, DXVK, DXMT, vkd3d-proton, MoltenVK and WineD3D. [Local performance selection](docs/RUNTIME_VALIDATION.md#本机性能优选) explains how launch history and frame measurements influence the choice.
- **Try an experimental engine.** Read the [ARM64 Wine notes](docs/RUNTIME_VALIDATION.md#arm64-wine) and [Mullion v8 setup](scripts/benchmarks/README.md#optional-mullion-v8-engine) first. The experimental MetalSharp path uses a separate Windows environment. Saves in the original environment stay there.
- **Use the keyboard.** Press **⌘N** to create an environment or **⌘O** to add a game. **⇧⌘K** stops all environments, including other running games. Save first.
- **Use Terminal.** Choose **MacBottle → Install MacBottle CLI…** to install the command-line companion.

</details>

## Build from source

Use a full installation of **Xcode 16 or later** with Swift 6. Open Xcode once to finish installing its components. The first build downloads Swift packages.

```sh
git clone --depth 1 https://github.com/shiaho777/MacBottle.git
cd MacBottle
xcodebuild -project MacBottle.xcodeproj -scheme MacBottle -configuration Debug \
  -derivedDataPath .build/xcode CODE_SIGN_IDENTITY="-" build
open .build/xcode/Build/Products/Debug/MacBottle.app
```

This creates a locally signed Debug build. If you already have a checkout, run the last two commands from its root.

## Further reading

| I want to… | Start here |
| --- | --- |
| Suggest a game or report a broken download | [Game request](https://github.com/shiaho777/MacBottle/issues/new?template=game-request.yml) · [Maintain the catalog](docs/GAME_CATALOG.md#maintaining-the-game-catalog) |
| Understand how games launch | [Architecture](docs/ARCHITECTURE.md) · [Wine engines](docs/ENGINE_DISTRIBUTION.md) · [Runtime validation](docs/RUNTIME_VALIDATION.md) |
| Compare graphics backends or test ARM64 Wine | [Benchmark guide](scripts/benchmarks/README.md) · [ARM64 Wine](docs/RUNTIME_VALIDATION.md#arm64-wine) |
| Report a bug or contribute | [Bug report](https://github.com/shiaho777/MacBottle/issues/new?template=bug.yml) · [Contributing](CONTRIBUTING.md) · [Roadmap](PROJECT_PLAN.md) · [Build status](https://github.com/shiaho777/MacBottle/actions/workflows/Build.yml) |

## License and credits

MacBottle is based on [Whisky](https://github.com/Whisky-App/Whisky) by Isaac Marovitz and is licensed under [GPL-3.0](LICENSE). See [NOTICE](NOTICE) for credits. MacBottle detects D3DMetal on your Mac and does not include it in the app bundle. Games and cover art belong to their respective owners.
