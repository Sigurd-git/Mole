# Burrow

Burrow is a macOS desktop companion for this Mole CLI fork. It uses an AppKit window, a local WebKit interface, and the CLI bundled alongside it. It supports Simplified Chinese and English, follows the system light and dark appearance, and runs without a local web server.

| Page | What you can do |
| --- | --- |
| Overview | Follow live CPU, memory, storage and network readings. Sort the process sample and load it ten rows at a time. |
| Storage | Open the filesystem root by default, or use Choose Folder to jump directly to another directory. Compare measured sizes, open subfolders, list large files and move a reviewed item to the Trash. |
| Applications | Search the inventory, review a selected app and its files, choose whether to keep personal data, and move eligible apps to the Trash. |
| Maintenance | Filter by name, path or scope. Review the selected count and estimated space before cleaning, then check the outcome. Inspect optimization tasks before running them. |
| Activity | Open recent cleanup, maintenance and preview sessions to see the operation counts recorded by the CLI. |

The menu bar displays live CPU use, memory use and macOS memory pressure. Open it for a health overview, CPU, memory, storage and disk activity, and network traffic. Sort the five busiest sampled processes by CPU or memory, inspect any entry, and request a normal quit for eligible applications after confirming. The popover also reports camera and audio input activity where macOS exposes it and summarizes completed work from the latest 40 local sessions. A missing sensor reading appears as a dash. Low latency mode and automatic updates are unavailable.

Use **Keep awake** for 30 minutes, one hour or two hours. **Clean screen** temporarily pauses keyboard and pointer input after confirmation and requires Accessibility permission. Press Esc to end it, or let it end on its own after two minutes. Closing the main window keeps the menu bar running; quitting Burrow ends both temporary modes.

Burrow requests administrator authorization for protected uninstalls and system maintenance through a native password dialog. The CLI runs as the current user and sudo scopes authorization to the operation’s private session. System cleanup scanning is opt-in. Cleanup rechecks each selection before removing it. The **App leftovers** filter shows eligible old caches and logs from apps that are no longer installed. Select them separately to move them to the Trash. They are excluded from regular batch selection and from the estimate of space freed. Owner-managed items and overlapping parent directories are shown for review. Storage and application removal also use the Trash.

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
