# Agent Relay

An Omarchy shell plugin that keeps an eye on your AI agent subscription and
passes the baton between accounts. The bar shows the account new sessions are
using, how much of its 5-hour and weekly limits is gone, and how long until
each resets. With more than one account signed in, it can also switch between
them for you once you turn that on.

```
mzi │ 68% 20% │ 42 5D
```

| Section | Shows |
|---|---|
| `mzi` | The first three characters of the active account's name |
| `68% 20%` | 5-hour usage, then weekly usage |
| `42 5D` | Time until the 5-hour window resets, then the weekly one |

Time left reads as plain minutes under an hour (`42`), whole hours under a day
(`3H`), and whole days beyond that (`5D`).

Every part is colored by how close it is to its limit: the bar's normal text
color, the theme's warning color from 60%, and its urgent color from 85%. The
account name takes the color of whichever of its limits is closer, and turns
urgent when the account is signed out. A dimmed dash means no number is known
yet.

On a vertical bar the same values stack one per line, without the `%` signs.

## Switching accounts

Agent Relay works with the accounts Omarchy already keeps for Claude, Codex,
and Grok (`omarchy agent account list`). It switches with
`omarchy agent account use`, the same command the Agents panel uses, so
Omarchy moves the sign-in and shows its usual notification.

Automatic switching is **off** after install: until you turn it on, Agent
Relay only shows usage and switches only when you click an account in the
popup. Turn it on with the **Auto-switch** toggle in the popup, or:

```bash
omarchy bar set io.github.mzihin91.agent-relay autoSwitch true --json
```

Once it is on, the rule:

1. Of the accounts that still have room, use the one whose **weekly limit
   resets soonest**. Its unused allowance is the first to expire.
2. When that account's **5-hour limit runs out**, it stops being a candidate,
   so new sessions move to the next account in line.
3. When its 5-hour window **resets**, it is a candidate again, and still the
   soonest weekly reset, so Agent Relay **switches back**.

Details:

- An account counts as "out" once a limit reaches 100% (the
  `exhaustedAt` setting). A spent weekly limit counts too.
- A window whose reset time has passed is treated as reset, even before the
  next usage check confirms it.
- Signed-out accounts, and other sign-ins to the same subscription (same
  email), are never switched to.
- If every other account is out as well, it stays where it is.
- Picking an account by hand, from the popup, the Agents panel, or
  `omarchy agent account use`, is respected: Agent Relay stays on it until it
  runs out, then the rule takes over again. **Resume auto-switch** in the
  popup ends that early.
- A switch that fails isn't retried for that account for 5 minutes, and there
  is at least a minute between automatic switches.
- With Claude, running sessions follow the switch on their next message. With
  Codex and Grok, new sessions use the new account and running ones stay where
  they started. This is how Omarchy's account switching works.

## Usage

- **Hover:** the full account name and plan, both limits with exact
  percentages and reset times, the auto-switch state, and the last switch with
  its reason.
- **Click:** a popup listing every account with its usage and reset times.
  Click an account to move new sessions to it. The **Auto-switch** toggle there
  is saved to your settings.
- **Right-click:** check usage now.

## Install

Requires Omarchy 4.5 or later, with the shell plugin system and agent
accounts (`omarchy agent account`).

From its git repository:

```bash
omarchy plugin add https://github.com/mzihin91/agent-relay.git
omarchy plugin enable io.github.mzihin91.agent-relay
```

Or copy this folder to `~/.config/omarchy/plugins/io.github.mzihin91.agent-relay/`,
then put it on the bar:

```bash
omarchy bar put io.github.mzihin91.agent-relay --section center
```

Sign in to a second account from the Agents panel (the **+**), or with
`omarchy agent account add`. With a single account, Agent Relay shows its
usage and doesn't switch anything.

## Settings

Set these on the widget's entry in `~/.config/omarchy/shell.json`. The
manifest also describes them as a settings schema, so they show up in any
Omarchy screen that edits bar widget settings.

| Key | Default | Meaning |
|---|---|---|
| `provider` | `claude` | Which agent's accounts to track: `claude`, `codex`, or `grok` |
| `autoSwitch` | `false` | Switch accounts automatically |
| `exhaustedAt` | `100` | Percentage at which a limit counts as used up (50–100) |
| `warnAt` | `60` | Warning color from this percentage |
| `criticalAt` | `85` | Urgent color from this percentage |
| `refreshMinutes` | `5` | How often to check usage; `0` turns it off |

```json
{ "id": "io.github.mzihin91.agent-relay", "provider": "claude", "exhaustedAt": 98 }
```

## Dependencies and data

- **Omarchy's agent tools:** `omarchy-agent-usage-update`,
  `omarchy-agent-account-use`, and the usage records they keep in
  `~/.local/state/omarchy/agents/usage/`. All ship with Omarchy.
- **No credentials:** Agent Relay never reads tokens or sign-in files. It
  reads only the usage record Omarchy writes, and leaves signing in, token
  refresh, and the switch itself to Omarchy's commands.
- **Network (disclosed):** every `refreshMinutes` (every 2 minutes while the
  active account is within 10% of its 5-hour limit), it runs
  `omarchy-agent-usage-update --limits-only <provider>`. That is Omarchy's own
  collector, and it asks the provider for each account's current limits. The
  Agents widget makes the same check on its own timer. Set `refreshMinutes`
  to `0` to rely on that alone.
- **One switcher:** the watching and switching run in the plugin's service,
  once, however many monitors show the bar. A replacement bar that can't
  reach plugin services still shows usage, but doesn't switch.

## Development

```bash
node --test tests/                       # switching rule and formatting
omarchy plugin validate .
qmllint -I "$OMARCHY_PATH/shell" *.qml
omarchy agent look plugin . --set fallbackAllowed=true
```

`Model.js` holds every decision as pure functions; `Tracker.qml` reads the
record, ticks the clock, and runs the commands; `Service.qml` is the single
switching instance; `BarWidget.qml` and `AccountRow.qml` draw it.

## Removal

```bash
omarchy plugin disable io.github.mzihin91.agent-relay
omarchy plugin remove io.github.mzihin91.agent-relay
```

Agent Relay keeps no state of its own. Your accounts, and whichever one was
active last, stay as they are in Omarchy.

## License

MIT
