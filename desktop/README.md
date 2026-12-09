# Burrow

Burrow is a macOS desktop companion for this Mole CLI fork. It uses an AppKit window, a local WebKit interface, and the CLI bundled alongside it. It supports Simplified Chinese and English, follows the system light and dark appearance, and runs without a local web server.

| Page | What you can do |
| --- | --- |
| Overview | Follow live CPU, memory, storage and network readings and sort the sampled processes. |
| Storage | Choose a folder, compare measured sizes, open subfolders, list large files and reveal items in Finder. |
| Applications | Search and sort the CLI inventory, see the install source and open the CLI's uninstall selector in Terminal. |
| Maintenance | Preview cleanup and optimization in the window, then confirm a handoff to the interactive CLI in Terminal. |
| Activity | Review recent sessions from the CLI's operation history. |

The desktop app does not start administrative actions from its background bridge. A confirmed handoff opens the same bundled CLI in Terminal, where it rechecks the Mac and handles any additional permissions or confirmations.

## Build and run

From the repository root on macOS, with Xcode command line tools and the Go toolchain specified in `go.mod`:

```sh
desktop/build.sh
open .artifacts/desktop/Burrow.app
```

You can pass a custom `Burrow.app` output path to `desktop/build.sh`. The bundle targets macOS 12 and later and contains native Intel and Apple Silicon binaries. The build is ad hoc signed for development. It has no Developer ID signature or notarization.

## Test on macOS

The **Desktop macOS** GitHub Actions workflow builds and verifies the universal bundle on Intel and Apple Silicon runners. It opens an AppKit window and checks real CLI status sampling, scans a temporary folder, filters the installed app inventory, runs maintenance previews, and checks operation history. A successful job uploads the app archive, a screenshot of the native window, and the smoke report.

For a local native smoke run after building:

```sh
desktop/tests/run.sh .artifacts/desktop/Burrow.app .artifacts/desktop/smoke
```
