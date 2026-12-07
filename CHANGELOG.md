# Changelog

All notable changes are listed here. The format follows [Keep a Changelog](https://keepachangelog.com),
and versions follow [Semantic Versioning](https://semver.org).

## [0.5.0] - 2026-12-06

First public release (alpha).

### Added
- Host menu on the host Mac is now built, opened and set to open at login by the installer (`--repair` adds it to existing installs).
- "Open this menu at login" toggle in the host menu.
- Docs: install guide, troubleshooting, architecture, third-party notices, security policy.
- GitHub issue forms, pull request template, release and secret-scan workflows.

### Changed
- Updates come from `github.com/adi-075/Homestack`. Install with `git clone`, and `./update.sh` does a `git pull`.
- Remote access (WireGuard / Tailscale) is turned off until it's tested. Home network only for now.

### Fixed
- Keychain access for the host menu is re-granted after each local build.

## [0.4.2]

### Fixed
- `hsjump` login refused by macOS because its shell wasn't in `/etc/shells`.
- `hsjump` blocked when Remote Login was limited to certain users.
- SSH config broke on the space in "Application Support".
- Leftover tunnels kept port 17878 busy after a crash.
- VM list collapsed in the menu.

### Added
- Seven distros with badges, desktop VMs, QEMU engine, patching and patch schedules, host menu.

## [0.1.0 - 0.4.1]
- Private development versions.
