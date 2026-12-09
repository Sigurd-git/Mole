# Burrow

Burrow is a macOS desktop companion for this Mole CLI fork. It uses an AppKit window, a local WebKit interface, and the CLI bundled alongside it. It supports Simplified Chinese and English, follows the system light and dark appearance, and runs without a local web server.

| Page | What you can do |
| --- | --- |
| Overview | Follow live CPU, memory, storage and network readings. Sort the process sample and load it ten rows at a time. |
| Storage | Choose a folder, compare measured sizes, open subfolders, list large files and reveal items in Finder. |
| Applications | Search the inventory, review a selected app and its files, choose whether to keep personal data, and move eligible apps to the Trash. |
| Maintenance | Preview cleanup and optimization, confirm execution, and review the result in the window. |
| Activity | Review recent sessions from the CLI's operation history. |

The menu bar displays live CPU use and macOS memory pressure while Burrow is running. Its popover shows memory, storage, network activity, and the busiest sampled processes. Closing the main window keeps the menu bar running.

Burrow runs the bundled CLI with user permissions. Cleanup and optimization skip administrator-only tasks. GUI uninstall supports ordinary apps that can be moved to the Trash without administrator or Homebrew access. The window shows a refusal when a selected app requires either.

## Build and run

From the repository root on macOS, with Xcode command line tools and the Go toolchain specified in `go.mod`:

```sh
desktop/build.sh
open .artifacts/desktop/Burrow.app
```

You can pass a custom `Burrow.app` output path to `desktop/build.sh`. The bundle targets macOS 12 and later and contains native Intel and Apple Silicon binaries. The build is ad hoc signed for development. It has no Developer ID signature or notarization.

Run `desktop/package.sh` after building to create and verify `.artifacts/desktop/Burrow-macos-universal.dmg`. Open the disk image and drag Burrow into Applications.

## Test on macOS

The **Desktop macOS** GitHub Actions workflow builds and verifies the universal bundle and mounts its disk image on Intel and Apple Silicon runners. It opens an AppKit window and checks real CLI status sampling, scans a temporary folder, filters the installed app inventory, runs maintenance previews, and checks operation history. The workflow uploads the universal `.dmg` as a standalone download and keeps the screenshots and smoke reports in separate artifacts.

For a local native smoke run after building:

```sh
desktop/tests/run.sh .artifacts/desktop/Burrow.app .artifacts/desktop/smoke
```
