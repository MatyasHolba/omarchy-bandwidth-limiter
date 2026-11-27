# Bandwidth Limiter for Omarchy

A bar widget for the Omarchy shell that caps download and upload speed — for the
whole computer or for individual running apps, like the download limiter in Steam.

![Bandwidth Limiter panel](preview.png)

## Why I made this

I change my download and upload limits quite often, and until now I did it by
typing `tc` commands into a terminal every time. I also wanted to try building a
plugin for Omarchy, so I took that simple everyday task and turned it into a bar
widget — now it's a click instead of a command I have to remember.

## Features

- **Compact bar icon** — a single speedometer icon, like other widgets. It turns
  into a slow speedometer in the warning color while a limit is in effect, is
  dimmed while limits are switched off, and its tooltip shows the exact limits.
- **One-click on/off** — right-click the bar icon (or use the switch in the panel)
  to pause all limits without losing them.
- **Whole-computer limits** — separate download and upload sliders from
  0.5 Mbit/s to 1 Gbit/s; the far right end means unlimited.
- **Per-app limits** — every running app that uses the network is listed; click
  one to give it its own download and upload caps.
- **Profiles** — save sets of limits (e.g. *Home*, *Mobile data*) and switch
  between them with one click when you change networks. Right-click a profile
  to rename or delete it.
- **Persistent** — limits are restored after a reboot and follow an app when it
  restarts.
- Live throughput of the active connection, English and Czech translations.

## Requirements

- Omarchy with the Quickshell-based Omarchy shell
- `iproute2` (`tc`), `nftables`, `python3`, `polkit` — all present on a standard
  Omarchy install
- Kernel modules `ifb`, `sch_htb`, `sch_fq_codel`, `act_mirred`, `act_connmark`,
  `cls_fw`, `cls_matchall`, `nft_socket` (shipped with the stock kernel)

## Installation

```bash
omarchy plugin add https://github.com/MatyasHolba/omarchy-bandwidth-limiter --enable
~/.config/omarchy/plugins/io.github.matyasholba.bandwidth-limiter/install.sh
```

The second step installs the small root helper described below and asks for your
password once (with `sudo` in a terminal, or a graphical polkit prompt otherwise).
Until it is installed the widget works, but limits are only saved, not applied.

## Usage

| Action | Result |
|---|---|
| Left-click the bar icon | Open the panel |
| Right-click the bar icon | Turn all limits on/off |
| Drag a slider | Set a limit (applied on release) |
| Click an app | Show its download/upload limits |
| Click a profile | Switch to it |
| `+` | New profile (a copy of the current one) |
| Right-click a profile | Rename or delete it |

Set the `showLabel` widget setting to `true` to also show the limit as text next to the icon.

A command-line interface is included too:

```bash
BW=~/.config/omarchy/plugins/io.github.matyasholba.bandwidth-limiter/bin/bwlimit
$BW set-global 50 10          # download 50, upload 10 Mbit/s (0 = unlimited)
$BW set-app chromium 5 0      # cap one app
$BW enable toggle             # pause/resume
$BW profile-new "Mobile data" # save a new profile
$BW profile-use Default
$BW status                    # JSON status
```

## How it works and what runs as root

Shaping network traffic needs root, so the plugin is split in two:

- **Unprivileged** (`BarWidget.qml`, `bin/bwlimit`): the UI and a Python controller.
  Limits are stored in `~/.config/omarchy/bwlimit.json`. Apps are identified by
  their systemd scope (cgroup), and only scopes belonging to your user are used.
- **Privileged helper** (`system/bwlimit-apply`, installed to
  `/usr/local/lib/omarchy-bwlimit/bwlimit-apply`): a short Bash script that
  treats every argument as untrusted and validates it (the interface must carry
  the default route, rates must be numeric, cgroup paths must exist and belong to
  the calling user). It only creates or removes its own objects:
  - an HTB qdisc tree on the default-route interface (upload),
  - an `ifb` device `bwl0` with the interface's ingress redirected to it (download),
  - an nftables table `inet omarchy_bwlimit` that classifies each limited app by
    cgroup — via the packet priority for upload and a private range of
    connection-mark bits (`0x7f000000`) for download. Other mark bits are left
    untouched, so VPN and firewall marks keep working.

  It refuses to touch an interface that already has custom traffic shaping,
  cleans up after itself if a setup fails half-way, and serializes concurrent
  calls with a lock.
- **polkit rule** (`/etc/polkit-1/rules.d/50-omarchy-bwlimit.rules`): lets only
  the installing user, in an active local session, run exactly that helper via
  `pkexec` without a password prompt, so moving a slider doesn't ask for it.
- `/etc/modules-load.d/omarchy-bwlimit.conf` loads the kernel modules at boot.

Nothing else on the system is modified, and no network requests are made.

## Removal

```bash
~/.config/omarchy/plugins/io.github.matyasholba.bandwidth-limiter/install.sh uninstall
omarchy plugin remove io.github.matyasholba.bandwidth-limiter
rm -f ~/.config/omarchy/bwlimit.json   # optional: forget saved limits
```

`install.sh uninstall` removes all active limits, the helper, the polkit rule and
the module list.

## Limitations

- Download limits act on traffic that has already arrived; TCP adapts within a
  few seconds, so speeds settle rather than cut off instantly.
- Apps are grouped by launch name, so all windows of one app share its limit.
- Per-app limits cover apps launched from the desktop (systemd user scopes),
  not system services.
- The limits apply to the interface with the default route; when you switch
  networks they move over automatically within ~15 seconds.
- If the interface already has custom traffic shaping (your own `tc` setup,
  SQM, cake), the helper refuses to apply limits rather than replace it.
- Any program running as your user can change the limits without a password
  (that is what the polkit rule allows). It cannot do anything else as root.

## License

MIT — see [LICENSE](LICENSE).
