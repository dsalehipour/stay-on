<img align="right" src="Assets/AppIcon.png" width="64" alt="Stay On app icon">

# Stay On

[Download the latest Stay On for Mac](https://github.com/dsalehipour/stay-on/releases/latest/download/Stay-On.zip) · macOS 14 or later · Apple silicon and Intel

Stay On keeps your Mac awake while **Codex**, **Claude Code**, or both run local tasks. Wait for the laptop icon in the menu bar to sparkle before closing the lid.

![Codex Desktop running tests with Stay On showing one active Codex task and one active Claude task](Assets/Screenshots/01-Codex-and-Claude.webp)

<p align="center">
  <a href="Assets/Screenshots/02-Closed-lid.webp"><img width="32%" src="Assets/Screenshots/02-Closed-lid.webp" alt="Stay On showing one Codex task and one Claude task running on battery with the lid closed"></a>
  <a href="Assets/Screenshots/03-Packing-up.webp"><img width="32%" src="Assets/Screenshots/03-Packing-up.webp" alt="Travel illustration with one task running in Codex and one in Claude as the laptop is packed"></a>
  <a href="Assets/Screenshots/04-On-the-move.webp"><img width="32%" src="Assets/Screenshots/04-On-the-move.webp" alt="Illustrated X-ray view of a backpack with Stay On showing one running task each for Codex and Claude"></a>
</p>

The backpack scenes illustrate both tasks running. **Keep an awake Mac on a stable, ventilated surface. Pause Stay On and let your Mac sleep before packing it.** [Apple’s ventilation advice](https://support.apple.com/en-us/102336)

<p align="center">
  <a href="Assets/Screenshots/05-Menu-bar.webp"><img width="49%" src="Assets/Screenshots/05-Menu-bar.webp" alt="Menu bar controls with separate Codex and Claude switches, task counts, and power status"></a>
  <a href="Assets/Screenshots/06-Settings.webp"><img width="49%" src="Assets/Screenshots/06-Settings.webp" alt="Stay On settings for battery reserve, temperature limits, task inactivity, and login"></a>
</p>

## Stay On vs. `caffeinate`

Both can prevent idle sleep. Stay On also requests a temporary lid override so your tasks can keep running **with the lid closed on battery**. [Apple treats lid closure separately from idle sleep](https://developer.apple.com/documentation/iokit/kiopmassertiontypepreventuseridlesystemsleep), and [`caffeinate -s` requires AC power](https://github.com/apple-oss-distributions/PowerManagement/blob/main/caffeinate/caffeinate.8).

| Feature | `caffeinate` | Stay On |
| --- | --- | --- |
| Prevent idle sleep | Yes | Yes |
| Closed lid on battery | No | Yes, within limits |
| Detect active Codex and Claude Code tasks | No | Yes |
| Release the sleep hold | On timeout or process exit | When tasks end or a limit is reached |
| Battery and heat limits | No custom limits | Adjustable in Settings |
| Controls | Terminal | Menu bar |

For a single Terminal build, `caffeinate -i make` keeps your Mac awake until the build finishes. If you use `caffeinate -w` to watch the Codex app, it waits for the app to quit. Stay On lets your Mac sleep after the last task finishes, even if Codex and Claude stay open.

## Install or share

1. Unzip the downloaded file. Drag **Stay On.app** to Applications and double-click it. No scripts or build tools are required to run the app.
2. Move the pointer to the top edge if your menu bar hides automatically. Click the laptop. You can also reopen the app from Applications if the icon is hidden.
3. To start automatically on another Mac, choose the gear and turn on **Open at login**.
4. Choose **Settings → Export App as ZIP** for a fresh copy in Finder. Your personal settings, exports and logs stay on this Mac.

The build targets macOS 14 and newer, with Apple silicon and Intel binaries. Only the Apple silicon Mac on macOS 26.6.2 was tested. The app uses local ad hoc signing and has no Apple notarization. A transferred copy may be blocked by Gatekeeper. Verify the source before opening a transferred app. [Apple’s guidance](https://support.apple.com/en-us/102445)

### Upgrading from Codex Lid Awake

Turn off **Open at login** in the old app, then quit it. Launch Stay On and enable **Open at login** if you used it before. When Stay On has no saved settings it copies the previous preferences, activity log and exports into its own folder. Existing Stay On files are preserved.

## Menu bar status

| Icon | What it means |
| --- | --- |
| Sparkle | The helper has accepted a hold for an active task. |
| Empty screen | Waiting for a task, starting up, or letting macOS handle a powered external display. |
| Pause bars | The switch is off. Normal lid sleep applies. |
| Exclamation point | A safeguard is active or the app cannot confirm task or power status. Check the status message before closing the lid. |

Use the Codex and Claude switches to choose which apps can keep the Mac awake. Both start enabled. Each row shows the number of running tasks. **Stay awake during tasks** pauses or resumes both without changing your selections. Stay On releases its hold when the last task finishes or a safeguard takes effect.

The Claude switch covers local Claude Code sessions, including scheduled Code runs in Claude Desktop and compatible native CLI sessions. Idle workers and sessions marked waiting do not keep the Mac awake. A scheduled run must already be working when you close the lid. This app cannot wake a sleeping Mac to start a future task. Browser chats, ordinary cloud chats and Cowork sessions without a local Claude Code status file are outside this detection method.

The gear opens settings. **Activity Log** opens a local event log with UTC timestamps. **Quit** stops monitoring and releases the hold. To stop using the app across logins, turn off **Open at login**, then quit.

### Update from the menu bar

From version 1.3.0, Stay On checks GitHub when it starts and every hour while running. A dot appears on the laptop icon when a new build is available. Click the laptop and choose **Update to …** to see the version change. Keep the lid open and choose **Update & Restart**. Monitoring pauses briefly. Wait for the sparkle to return before closing the lid during a task. **Later** leaves the app running.

Choose **Check for Updates** in the menu, or press **⌘U** with the menu open, to check now. In **Settings**, click **Check for updates** to cycle through **Hourly**, **Daily**, **Weekly** and **Manually**. Manual mode disables background checks. On versions before 1.3.0, download the latest ZIP once and replace the old copy while it’s closed.

From version 1.3.1, updates come straight from this repository’s public releases. No GitHub account or other tools are needed. Version 1.3.0 needs [GitHub CLI](https://cli.github.com/), signed in with `gh auth login`, to update itself. Without it, download the latest ZIP once and replace the old copy while it’s closed. Keep the app named **Stay On.app** in a writable Applications folder. Task monitoring works independently of GitHub access.

Stay On checks the ZIP’s SHA-256 digest and Ed25519 signature before extraction, then verifies its macOS code signature, bundle identity and release tag. The previous app is saved as a ZIP in `~/Library/Application Support/Stay On/Previous Versions`. To restore it, quit Stay On, unzip that copy and replace the app in Applications. Updates leave your preferences and activity log in place.

Keyboard controls in the panel include Tab, Shift-Tab and arrow keys to move focus, Space or Return to activate, Command-comma for settings, Escape to go back or close, and Command-Q to quit.

## How it works

For Codex, the app checks recent in-progress tasks in the local Codex databases, opened read-only. It checks that a live Codex process has the matching session file open.

For Claude, the app checks the per-process JSON records in `~/.claude/sessions`. Only a busy session with a matching live Claude worker can qualify. A long-running session can stay eligible through recent file modification times in `~/.claude/projects`. The app never opens conversation transcripts to read their contents or installs hooks. Task detection stays local. Update checks request release metadata from GitHub, and confirming an update downloads the ZIP and its signature. These requests are made without signing in. No task records, settings or activity logs are sent. The local log contains state changes, task counts, battery and thermal information.

The two checks are independent. A task in one app can keep the Mac awake even if the other app is unavailable. The app relies on local session formats and macOS power controls that may change in future releases.

A per-user supervisor applies the Mac-wide IOKit lid setting and a temporary idle-sleep assertion during matching work. It restores the lid setting when work ends, the app quits, or the reader stops responding. On AC power with an external display it leaves closed-display behavior to macOS. The menu shows the supervisor's status. There is no persistent change to the global pmset sleep configuration.

Settings are stored at `~/Library/Application Support/Stay On/settings.plist` and loaded automatically. The same folder holds `activity.log` and any exported ZIP files under `Exports`. The system manages Open at Login separately. Other installations start with their own defaults.

| Setting | Default | Effect |
| --- | --- | --- |
| Battery reserve | 20% | Release the hold at or below this charge on battery. |
| Check for updates | Hourly | Check for new GitHub releases at startup and at the chosen interval. Use Manually to turn off automatic checks. |
| Temperature limit | Serious | Release the hold when macOS reports this thermal state or higher. Select Warm for an earlier cutoff. |
| Task inactivity | 60 min | A task with no updates for this long no longer qualifies, including a long silent command. |
| Check interval | 2 sec | Time between checks for active tasks. |
| Helper timeout | 15 sec | Release the hold if checks stop arriving. Must exceed the check interval. |

## Build from source

Clone this repository or unzip the source. Double-click **Package.command**, or run `./Package.command` inside its directory with current Xcode Command Line Tools installed. It generates the icon sizes, builds both architectures and signs, zips, extracts and checks the app. The app and ZIP appear under **Packages**. A subsequent build keeps previous packages. The optional first argument sets the destination.

The build defaults to ad hoc signing. A developer can set `SIGNING_IDENTITY` for their own certificate. The build does not submit anything to Apple. The original generated icon and the exact prompt are in **Assets**.

Run `python3 Tests/test-reader.py` to exercise task recognition with a temporary database. Run `bash Tests/test-policy.sh` to exercise the battery, dock, thermal and task rules. Run `python3 Tests/test-claude.py` to check Claude worker identity, stale and waiting sessions, app switches and mixed workloads. Run `bash Tests/test-storage.sh` to check new installations and upgrades. These tests use temporary files and do not change power settings.

Run `bash Tests/test-popover.sh` from a logged-in Mac desktop with Swift 6. It opens a real AppKit popover in two places and checks its position as the content changes height. To check the original issue in Stay On, use an automatically hidden menu bar, click the laptop, and move down to the gear promptly. Once the bar retracts, open Settings, expand Advanced, and go back. The top edge should stay in place. Repeat using ⌘, and Escape.

## Automatic releases

When app code, bundled assets, packaging or the release workflow changes on `main`, [GitHub Actions](https://github.com/dsalehipour/stay-on/actions/workflows/release.yml) runs the tests and builds a universal Mac app. It publishes the verified app as `Stay-On.zip` in [GitHub Releases](https://github.com/dsalehipour/stay-on/releases). The download above follows the latest successful release. README and screenshot edits alone leave it unchanged.

Set the version and build number in `Assets/Info.plist` when shipping a new version. Updates with the same version get a distinct release tag. The workflow embeds this tag in the app so the updater can distinguish repeat builds. No manual ZIP upload or README edit is needed.

The signing step uses the repository’s `STAY_ON_UPDATE_SIGNING_KEY` Actions secret and publishes `Stay-On.zip.sig` alongside the ZIP. The public key lives in `Assets/Info.plist`. Existing installations trust this key, so changing it requires a coordinated transition. Run `bash Tests/test-updates.sh` to check scheduling, release ordering, signed-out downloads, signature and identity validation, and rollback on launch failure.

## Changes in 1.3.1

Updates download directly from public GitHub releases. GitHub CLI and a GitHub account are no longer needed.

## Changes in 1.3.0

Check for new GitHub releases automatically, review an update in the menu bar and restart into the verified build. Stay On keeps a copy of the prior app for recovery.

## Changes in 1.2.1

The panel remembers the laptop icon’s location each time it opens. Settings, Advanced and status updates stay below that location even if the menu bar hides.

## License

Stay On is available under the [MIT License](LICENSE).
