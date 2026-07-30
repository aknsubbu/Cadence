# Building & Installing Cadence

Detailed build, test, and install instructions. For the two-minute version, see the [`README.md`](../README.md#get-it-running) "Get it running" section — this doc exists for the parts that don't fit there: exact command-line flags, what a fresh clone's first build actually does, and what to do when something doesn't go smoothly.

## Requirements

- **macOS 14 (Sonoma) or later** to run the app.
- **A full Xcode 15+ install** to build it (Xcode 26.6 is the version this was last verified against). Command Line Tools alone are not enough — `xcodebuild` needs the full app bundle.
- **No Apple Developer account required.** The project's targets use `CODE_SIGN_STYLE = Automatic` with no team configured, which resolves to macOS's "Sign to Run Locally" identity — free, and sufficient for running the app on the machine that built it.
- **Apple Silicon is recommended, not required to build.** The in-process AI embedding pipeline (`mlx-swift-lm`) needs Apple Silicon; the rest of the app is architecture-agnostic. Intel-Mac build/run is untested, not known-broken.
- There is no root Swift Package manifest — this is a plain `.xcodeproj`, so `swift build` / `swift test` don't apply anywhere in this repo.

## 1. Clone

```sh
git clone https://github.com/aknsubbu/Cadence.git
cd Cadence
```

## 2. Point `xcodebuild` at a full Xcode install

Only needed once per machine, and only for the command-line path — the Xcode GUI doesn't care about this setting.

```sh
sudo xcode-select -s /Applications/Xcode.app
xcodebuild -list -project Cadence.xcodeproj   # sanity check — should print the "Cadence" scheme
```

If this errors with something like `xcode-select: error: tool 'xcodebuild' requires Xcode`, Command Line Tools are selected instead of full Xcode — install Xcode from the App Store or [developer.apple.com/download](https://developer.apple.com/download/applications/) first, then re-run the command above.

## 3. Open in Xcode and build (the recommended path)

```sh
open Cadence.xcodeproj
```

The **first** time the project opens, Xcode resolves Swift Package Manager dependencies over the network — GRDB, swift-markdown, Yams, and `mlx-swift-lm`'s full transitive graph (`mlx-swift`, `swift-transformers`, `swift-huggingface`, `swift-nio`, `swift-crypto`, and several more). This can take a few minutes on a fresh clone; the progress spinner is next to the scheme selector, top-left. Subsequent opens are instant since the resolved graph is cached in `~/Library/Developer/Xcode/DerivedData`.

Once resolution finishes:

1. Confirm the scheme reads **Cadence** and the destination is **My Mac** (top toolbar).
2. **⌘B** — build.
3. **⌘R** — run. First launch prompts you to pick or create a vault folder; there's no seeded data.
4. **⌘U** — run the `CadenceTests` unit test target (Swift Testing, 46 files).

## 4. Command-line build

Equivalent to Option A above, scriptable and CI-friendly. `-derivedDataPath build` keeps build output inside the repo (in a git-ignored `build/` folder) instead of scattering it into `~/Library/Developer/Xcode/DerivedData`, which makes the output path predictable for the install step below.

```sh
xcodebuild -project Cadence.xcodeproj -scheme Cadence -configuration Release \
  -derivedDataPath build \
  clean build
```

On success, the app bundle is at:

```
build/Build/Products/Release/Cadence.app
```

Run it directly without installing anywhere:

```sh
open build/Build/Products/Release/Cadence.app
```

### Running tests from the command line

```sh
xcodebuild -project Cadence.xcodeproj -scheme Cadence \
  -destination 'platform=macOS' \
  test
```

## 5. Install to `/Applications`

```sh
cp -R build/Build/Products/Release/Cadence.app /Applications/
```

### First launch — Gatekeeper

The build above is **locally signed** ("Sign to Run Locally") but **not notarized** by Apple, since that requires a paid Developer account. macOS Gatekeeper will refuse a plain double-click on the first launch with a dialog along the lines of *"Apple could not verify 'Cadence' is free of malware."* This is expected for any app built and distributed this way, not specific to Cadence. Two ways to clear it, either is a one-time step:

- **Finder:** right-click (or Control-click) `Cadence.app` in `/Applications` → **Open** → confirm **Open** in the dialog. This whitelists the specific binary.
- **Terminal:** strip the quarantine attribute the download/build process attached, then open normally:

  ```sh
  xattr -cr /Applications/Cadence.app
  open /Applications/Cadence.app
  ```

After either path, Cadence launches like any other installed app from then on — Dock, Spotlight, double-click, no repeat prompt, unless it's rebuilt and re-copied (each new build gets a fresh quarantine flag if it was moved through Finder/AirDrop/a browser download; a local `cp` from Terminal, as above, does not add one, but re-running the Finder "Open" bypass never hurts).

### Uninstalling

```sh
rm -rf /Applications/Cadence.app
```

Cadence's own data (your vault) is untouched by this — it lives wherever you pointed the vault picker, entirely outside `/Applications`.

## 6. Cleaning a stuck build

```sh
rm -rf build
rm -rf ~/Library/Developer/Xcode/DerivedData/Cadence-*
```

Then reopen the project (or rerun `xcodebuild`) to force a full re-resolve and rebuild.

## Troubleshooting

| Symptom | Fix |
|---|---|
| `xcodebuild: error: ... requires a full installation of Xcode` | Command Line Tools are active instead of full Xcode. Run `sudo xcode-select -s /Applications/Xcode.app`. |
| Dependency resolution spins forever on first open | Xcode menu → **File → Packages → Reset Package Caches**, then **File → Packages → Resolve Package Versions**. Requires network access to GitHub. |
| `xcodebuild -list` doesn't show the `Cadence` scheme | The scheme may be marked user-specific rather than shared. Open the project in Xcode once first — Xcode auto-shares schemes on first open in recent versions — then retry from the command line. |
| Build succeeds but the app won't launch, or crashes immediately on an Intel Mac | Known: the MLX embedding pipeline is Apple Silicon–only. Not yet verified to fail gracefully on Intel — see the README's "Known gaps." |
| Gatekeeper keeps re-blocking after every rebuild | Expected if you're re-copying via Finder/AirDrop each time (each of those re-adds the quarantine flag). Use the `xattr -cr` + `cp -R` combination from a single Terminal session instead, or repeat the right-click → Open bypass — it's a few seconds either way. |
