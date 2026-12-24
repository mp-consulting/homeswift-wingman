# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow
[Semantic Versioning](https://semver.org/).

## [Unreleased]

- Wingman always shares one menu bar icon with the other MP Consulting apps while two or more are running. The switch for it is gone.

## [0.5.1] - 2026-12-24

- Answer paired bridges with an error (503), not an empty home, until HomeKit has loaded the homes or while Wingman has no access to Home data, and send a `homes` event once they can be read. A Homeswift bridge that asked just after Wingman started could remove every accessory it mirrors, until its next refresh.

## [0.5.0] - 2026-12-17

- Share one menu bar icon with the other MP Consulting menu bar apps while two or more are running ([menubar-kit](https://github.com/mp-consulting/menubar-kit)). Choosing Homeswift Wingman there opens the usual panel; an error in its status line shows under its name. Settings › "Share one icon with other MP Consulting apps" keeps Wingman's own icon.
- `PROVISION=1` builds register the Mac they run on with the team, so the development profile includes it. They built for a generic Mac before, for which Xcode registers no device.

## [0.4.1] - 2026-11-11

- Read missing accessory serial numbers automatically and notify paired bridges when they arrive, so Home Link does not mistake accessories already in Apple Home for absent ones. Retry failed reads on inventory requests and reachability changes, without repeatedly reading identities already known.

## [0.4.0] - 2026-11-06

- A refusal by one of Wingman's switches names it in `setting` (`allowChanges`, `allowStructure`, `allowSecurity`), so a bridge can say which to turn on.
- The Home tab lists what paired bridges asked for above the rooms, the latest eight, newest first, as apple-mail-mcp's panel does: pairing, Read All, accessory changes, scene runs and edits to rooms, zones, groups, scenes and automations, by name, each marked made, refused (with the setting that refused it) or failed (with HomeKit's reason). Hover a row for the bridge and how long it took. The last 100 are kept across relaunches, beside the pairings.
- Serve the Home Link, so a Homeswift bridge can keep Apple Home's rooms, zones and groups in step with its own (`home-link` in `/info`'s features). `/homes` now gives each home its Default Room, its zones' ids and room ids and its service groups, and each accessory its room's id (`null` in the Default Room). With **Let bridges edit rooms, scenes and automations** on, bridges can create and delete rooms, move an accessory to a room by id or to the Default Room, create, rename and delete zones and change their rooms, and create, rename and delete service groups and change their services. Changes to zones, service groups and service names made in the Home app are now `homes` events.
- A service group left with no services (its accessories removed or added again under new ids) no longer holds its name: the Home app doesn't show it, so bridges may create or rename a group with that name.
- Turning **Let bridges change accessories** on or off is now a `settings` event, so bridges see at once whether they may edit.
- Two homes changing in the same second now make a `homes` event each, instead of one for the first.
- Recover by itself when macOS's Local Network privacy setting blocks Wingman's Bonjour advertisement ("Server failed: -65563: ServiceNotRunning", or a server bridges cannot find). Wingman restarts the server until Bonjour confirms the advertisement (after 10 seconds, backing off to a minute, or to 5 minutes while a bridge is connected by address), so it comes back once access is allowed, or after the Mac wakes, without a relaunch. Meanwhile the panel says "Hidden from bridges: check Local Network access" and offers **Open Local Network Settings**.
- Each switch in Settings › Connection & access now says, under it, what bridges can't do while it is off, and when it has no effect because bridges can't change accessories.

## [0.3.0] - 2026-11-02

- Serve Apple Home's rooms, scenes and automations to paired bridges, so Homeswift can show and edit them: `GET /scenes` and `GET /automations` list them with their actions, triggers and conditions; bridges can run scenes, and, with the new **Let bridges edit rooms, scenes and automations** (Settings › Connection & access, off by default), rename rooms, move accessories between rooms, rename, change, create and delete scenes, and turn on or off, rename, retime, change and delete automations. `/info` lists the `structure` feature, each home in `/homes` says whether this Mac's user may edit it, and `scenes`, `automations` and `settings` events tell bridges of changes. Demo mode has scenes and automations to try them on.
- Add **Let bridges operate locks and doors** (Settings › Connection & access, off by default). Turned on, paired bridges may write lock, garage door and alarm targets, so a Homeswift bridge can lock and unlock a door after its user confirms; off, they are refused as before.
- Tell paired bridges when Apple Home's structure changes: an accessory added or removed, a room or a name changed, or a change of reachability is now a `homes` event in `GET /events`, so a bridge reads the homes again within a couple of seconds instead of at its next periodic refresh. Every event now has a `kind` (`value` or `homes`).
- Fix bridges on the network failing with "cannot reach Wingman (uncleanShutdown)" right after pairing. Wingman closed each connection as soon as its response was queued, which stalled larger responses such as the homes and dropped them after about 10 seconds; it now ends the response cleanly and waits for the bridge to hang up.
- Add a clearly labelled demo mode (Settings › Demo, or Try Demo Mode when there is no home) that serves a synthetic home, and a built-in demo bridge that pairs over TLS, switches a light and is refused a lock change, so Wingman can be evaluated without HomeKit devices or a Homeswift bridge.
- Hide the empty Catalyst window that appeared at launch and after granting Home access. It stays on screen, transparent and click-through: HomeKit refuses accessory changes from an app without a window on screen, which made 0.2.0 builds 5 and 6 fail every write with `HMErrorDomain 80`.
- Every build, App Store and TestFlight ones included, installs as "Homeswift Wingman.app" (it was "HomeswiftWingman.app"); the process is now "Homeswift Wingman". The bundle identifier, Home permission and paired bridges are unchanged.
- Prepare a sandboxed macOS 27.0.1+ App Store configuration with Apple-managed updates, privacy manifest, archive/export tooling, and regression coverage.

## [0.2.0] - 2026-10-25

- Report HomeKit identification support and forward Identify writes to its native identification action.
- Copy the pairing code on click, with a copy icon and visible confirmation.
- Add spacing between the menu-bar icon and the panel.

### Fixed

- Reject non-finite event wait durations and malformed or oversized HTTP requests; bound connection counts and request lifetimes.
- Persist pairing and removal transactionally, report storage failures, and cancel a removed bridge's pending requests.
- Save last-seen timestamps periodically even when bridges poll frequently; allow retrying a failed listener on the same port.
- Preserve room expansion by HomeKit UUID across renames and sorting changes.
- Test and snapshot the actual AppKit panel with synthetic data; remove the obsolete standalone SwiftUI interface.
- First launch no longer waits for hostname resolution when creating the TLS certificate.
- Build installation selects the requested Debug or Release product when both exist.

### Changed

- Add daily update checks, release notes, download progress and signature-verified installation with relaunch. Sign release disk images for the updater.

- Adopt the winged-house icon for the app, menu bar and panel header.

- Open Home, Bridges and Settings in a borderless panel beneath the menu-bar icon, matching apple-mail-mcp’s layout.
- Check port availability while editing, with inline validation and Apply blocked for invalid or occupied ports.
- Use native Liquid Glass for the panel and action buttons on macOS 26+, with a material fallback on older systems.
- Refine the panel with a compact layout, pill navigation, clearer section hierarchy and accessible contrast.
- Named Homeswift Wingman; it began as a spike called Homeswift Sidecar, which served plain JSON on 127.0.0.1.

### Added

- `bin/dev` commands for local builds, provisioning, launch, restart, status, logs and tool checks, using a source
  copy outside Documents to avoid Xcode file-coordination stalls.
- A Mac Catalyst menu bar app that reads the Home app's homes, rooms, zones, scenes and accessories through HomeKit,
  follows their value changes, and writes values, refusing lock, garage door and alarm targets.
- A JSON API over TLS on every interface (port 8619): `/info`, `/pair`, `/status`, `/homes` (ids, HomeKit's ranges,
  each accessory's bridge and room, which ones are Matter), `/events` (numbered, with a long-poll: `?since=&wait=`),
  `/read`, `/write` (by characteristic id).
- Bonjour: `_homeswift-wingman._tcp`, with the API version, Wingman's id and a hash of its homes in the TXT record.
- TLS with a self-signed P-256 certificate made at the first launch and kept in the keychain; bridges pin it.
- Pairing: a six-digit code for ten minutes from the panel; a token per bridge, kept only as its
  SHA-256; five wrong codes close the pairing; the panel removes a bridge.
- A menu-bar panel with Liquid Glass on macOS 26: Home, Bridges and Settings (Bonjour, the port,
  whether bridges may change accessories, open at login). `Scripts/test.sh` renders synthetic panel snapshots.
- `Scripts/release.sh` and `Scripts/make-dmg.sh`: a development-signed disk image and its GitHub release, for the
  Homebrew cask `mp-consulting/tap/homeswift-wingman`.
- CI: Debug and Release built unsigned on every push, regression tests and actual panel snapshots required, with images kept as artifacts.
