# App Usage (`io.github.dirkbeer.app-usage`)

An [Omarchy](https://omarchy.org/) shell plugin that tracks when you last used each desktop app and lists unused apps for removal, inspired by GrapheneOS's "Unused apps" screen.

## Features

- **Local window tracking**: Listens to Wayland active-window events in `omarchy-shell` and saves per-app last-used timestamps to `~/.local/state/omarchy/app-usage.json`. No network access and no extra systemd daemon.
- **Desktop app, web app, and TUI support**: Matches `.desktop` entries, Omarchy web apps, and Omarchy TUI launchers while respecting `launcher.hides`.
- **Package age and size**: Reads `pacman` install dates and package sizes so you can see how old each app is and how much disk space removal frees.
- **Unused / Never / All / Kept tabs**: Highlights apps that pass your unused-day threshold, lists never-used apps oldest-first, lets you exclude apps you want to keep, and supports instant search (`/`).
- **User-installed filter**: Toggle between **All apps** and **User only** (hides stock Omarchy apps and dependency packages) directly in the panel or press `u`.
- **Flexible sorting**: Sort by **Last used** or **Name**, ascending (`↑`) or descending (`↓`), from the panel buttons or with `s` / `o`.
- **Safe two-step removal**: Uses `omarchy-remove-launcher-entry` with inline confirmation so packages, web apps, TUIs, and Flatpaks uninstall cleanly.
- **Weekly desktop alerts**: Sends an optional weekly notification via `omarchy-notification-send` when apps pass your threshold.

## Dependencies

- Omarchy with `omarchy-shell` (Quickshell)
- `python3` (standard library only, used to read local `.desktop` / `pacman` metadata)

## Installation

```bash
omarchy plugin add https://github.com/dirkbeer/omarchy-app-usage.git --enable
```

Or place the widget in a specific bar section:

```bash
omarchy bar put io.github.dirkbeer.app-usage --section right
```

## Usage

- **Click the bar icon** (or run `omarchy-shell shell toggle io.github.dirkbeer.app-usage`) to open the panel.
- **Right-click the bar icon** (or press `r` inside the panel) to refresh `pacman` metadata.
- **Keyboard shortcuts inside the panel**:
  - `j` / `k` or `Up` / `Down`: Move selection
  - `Enter`: Open the selected app (or confirm armed removal)
  - `x` / `Delete`: Arm or cancel removal for the selected app
  - `u`: Toggle between all apps and user-installed apps only
  - `s`: Switch sort field (Last used / Name)
  - `o`: Flip sort direction (ascending / descending)
  - `/`: Focus the search filter
  - `Esc`: Cancel removal or close the panel

## Settings

Configure settings in the Omarchy bar settings UI or from the CLI:

```bash
# Number of days before an app counts as unused (default: 30, range: 1-365)
omarchy bar set io.github.dirkbeer.app-usage unusedDays 90

# Weekly desktop notifications when apps are unused (default: true)
omarchy bar set io.github.dirkbeer.app-usage notifyWeekly false

# Show unused app count beside the bar icon (default: true)
omarchy bar set io.github.dirkbeer.app-usage showUnusedBadge false

# Show only user-installed apps and hide stock Omarchy apps (default: false)
omarchy bar set io.github.dirkbeer.app-usage userOnly true

# Sort field: lastUsed or name (default: lastUsed)
omarchy bar set io.github.dirkbeer.app-usage sortBy name

# Sort order: asc or desc (default: asc)
omarchy bar set io.github.dirkbeer.app-usage sortDir desc
```

## Removal

```bash
omarchy plugin remove io.github.dirkbeer.app-usage
```

To also remove saved usage history:

```bash
rm -f ~/.local/state/omarchy/app-usage.json
```

## Development and Testing

```bash
omarchy plugin validate .
node --test tests/model.test.js
omarchy agent look plugin .
omarchy agent look plugin . --set previewUnusedCount=4
```

## License

MIT — see [LICENSE](LICENSE).
