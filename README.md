# Limits

A menu bar item, in the style of Apple's battery menu (like [BatteryTime](https://github.com/mwolfeio/batterytime) and
[StayAwake](https://github.com/mwolfeio/stayawake)), that shows how much of your Claude Code, Codex, and Cursor / Grok Bot usage limits you've used
across all your accounts, and when each one resets.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/menu-dark.png">
  <img src="docs/menu-light.png" width="308" alt="The Limits menu: a chart of how much of the week is free for Claude Code and Codex, then each account with its weekly and Fable bars, reset countdowns, and resets left">
</picture>

<sub>Made-up accounts. The middle account is hovered, so it shows % used instead of time to reset.</sub>

- **The icon** is two small pills, Claude Code on top and Codex below. Each one fills up with how much
  of the week is used, averaged over that service's accounts. It turns yellow at 75 % used and red at 90 %.
- **The chart** at the top shows how much of each service's weekly allowance is free across all its
  accounts, from a week ago to a week ahead. The past is solid; the week ahead is dashed and assumes
  no more use, so it steps up wherever an account resets. Hover it to read any moment. The past comes
  from Limits' own readings (`~/Library/Application Support/Limits/history.json`). Codex keeps its own
  readings in its session logs, so Codex's past week is filled in from day one. Claude's fills in as
  Limits runs, starting once every Claude account has been read.
- **Each account** shows its email, then a line per limit (Weekly, a model's own weekly limit such
  as Fable, 5-Hour) with a bar that fills up as it is used and the time until it resets. Hover the
  account to see the % used instead (and Codex's credits). Under the bars, **Resets** is a segmented
  bar: one pill per limit reset you can still use, at least three (more if you have more). Claude's
  Fable-only resets follow as a second group. The blue badge marks the account Claude Code or Codex
  on this Mac is signed in to right now.
- Click an account to open that service's usage page. **Option-click** it to remove it. Hover
  **Add Account** to add a Claude or a Codex (OpenAI) account. Hold **Option** while opening the menu
  for **Quit Limits**.

## Accounts

- **The ones you already use** show up on their own: whatever Claude Code (its Keychain item) and
  Codex (`~/.codex/auth.json`) are signed in to. Limits only reads these. It never renews them, so it
  can never sign Claude Code or Codex out. If one expires, using that tool once renews it.
- **Other accounts:** *Add Account* → *Add a Claude Account…* / *Add a Codex or OpenAI Account…* run the tool's own sign-in
  (`claude auth login`, `codex login`) in a private folder, so the browser opens and you sign in with
  that account. The result is a separate sign-in that belongs to Limits, which renews it as needed.
  Codex accounts live in `~/Library/Application Support/Limits/codex/<id>/auth.json`; Claude accounts
  in `~/Library/Application Support/Limits/accounts.json` (readable only by you, like Codex's own file).

This is the approach [CodexBar](https://github.com/steipete/CodexBar) takes for Codex.

Not affiliated with Anthropic or OpenAI.

## Where the numbers come from

The same endpoints Claude Code's `/usage` and Codex's status line use (`Sources/Fetch.swift`):
`api.anthropic.com/api/oauth/usage` and `chatgpt.com/backend-api/wham/usage`. Neither is a public API.
If Anthropic or OpenAI change them, `Fetch.swift` is the file to fix.

Claude's answer only lists the resets left when the request is labelled as Claude Code's, so Limits
labels its Claude requests that way (as CodexBar does). The endpoint also refuses requests that come
too often; Limits then keeps the last numbers and tries that account again 10 minutes later.

Thresholds and timings are in `Sources/Usage.swift` (`enum Limits`). Refresh is every 5 minutes, and
on opening the menu if the numbers are over two minutes old.

## Build and install

```sh
./build.sh          # swiftc + ad-hoc codesign → ./Limits.app (Command Line Tools only)
./install.sh        # LaunchAgent ~/Library/LaunchAgents/local.limits.plist, starts it now
```

Uninstall: `launchctl bootout gui/$(id -u)/local.limits; rm ~/Library/LaunchAgents/local.limits.plist`

## Developer flags

```sh
Limits.app/Contents/MacOS/Limits --dump            # every account's limits, fetched now (never renews a sign-in)
Limits.app/Contents/MacOS/Limits --snapshot DIR    # renders the menu (made-up accounts) and icon to PNGs, as in docs/
```

## Cursor / Grok Bot

Limits automatically detects the account signed into Cursor on this Mac. It reads Cursor’s local
`User/globalStorage/state.vscdb` database read-only and uses that session with Cursor’s dashboard.
It never renews the session or stores a copy of its token. If the session expires, open Cursor to
renew it. **Add Account → Connect Cursor / Grok…** opens Cursor to sign in.

The account shows **Total**, **Auto**, and **API** subscription usage separately, plus **Grok Bot**
when the account has an included allowance or an active trial. Unified plans with a current weekly
reset show their shared **Weekly** pool instead of obsolete monthly quotas. The chart and icon
track Total (or the shared Weekly pool), not the API subquota. Cursor history begins when Limits
first reads it. A missing Grok reset date is left unknown; that row shows its percentage instead.

Data comes from `cursor.com/api/usage-summary` and `cursor.com/api/dashboard/get-sand-usage-status`.
These private endpoints may change. An unavailable Grok response is indicated without hiding Cursor
usage. Modern encrypted Cursor tokens use the **Cursor Safe Storage** Keychain item; macOS may ask
for access. No browser cookies or Grok web sessions are imported.

Run the provider regression checks (no live credentials or network required):

```sh
swiftc -swift-version 5 Sources/Usage.swift Sources/Accounts.swift Sources/Fetch.swift Sources/Cursor.swift Tests/CursorTests.swift -o /tmp/limits-cursor-tests
/tmp/limits-cursor-tests
```
