# Omarchy SIP Softphone & Dialer 󰏲

A native SIP softphone, Quickshell top-bar widget, and PipeWire audio device manager for [Omarchy Linux](https://omarchy.org/) (Arch Linux + Hyprland).

Powered by the [`baresip`](https://github.com/baresip/baresip) SIP engine, with STUN/NAT traversal, PipeWire audio routing, incoming call notifications, and an in-app audio device drawer.

---

## Features

- 󰏲 **Top bar widget**: a phone icon in the Omarchy status bar. It shows registration status, flashes on incoming calls, and turns green during a call.
- ⌨ **Dialpad & panel**: open with `SUPER + ALT + P` or by clicking the icon. Includes a 3x4 keypad, DTMF during calls, a live call timer, recent calls, and a collapsible Speed Dial pane.
- 🟢 **Speed Dial & optional FreeSWITCH BLF**: save, edit, delete, and one-click dial named entries per SIP account, with optional live Busy Lamp Field (`Free`, `Ringing`, `Busy`, or `Unknown`) on FusionPBX and FSPBX.
- 🎚 **Audio device drawer**: switch microphones and speakers without leaving the dialer. Includes a test chime and a microphone boost.
- 🌐 **NAT traversal**: STUN and NAT pinhole keepalive, which prevents the one-way or no-audio problem behind home routers and CGNAT.
- 🔔 **Call monitor**: a background service announces incoming calls with desktop notifications and answer buttons.
- 💻 **CLI**: `omarchy-dialer` with `dial`, `hangup`, `answer`, `dtmf`, `status`, `speed-dial`, `codecs`, `set-codecs`, `devices`, `set-device`, `test-audio`, `logs`, and `monitor`.
- 🔗 **`tel:` link handler**: click `tel:` links in browsers and other apps (or run `omarchy-dialer dial tel:...`) to dial directly. `install.sh` registers `omarchy-dialer-tel.desktop` as the default `x-scheme-handler/tel` handler.
- 📜 **Live logs and call errors**: a log drawer in the panel, and a banner that explains failed calls (404, busy, and similar).

---

## Requirements

- Omarchy (Arch Linux with Hyprland and the Omarchy shell). The installer uses `pacman`.
- A SIP account: PBX or SIP provider hostname, extension, username, and password.
- A normal desktop login with a systemd user session. Run the installer from the desktop, not over plain SSH.

The installer installs `baresip`, `libpulse`, `jq`, and `python` if they're missing. PipeWire, WirePlumber, and Quickshell come with Omarchy.

---

## Install

This fork of [max38tech/omarchy-sip-dialer](https://github.com/max38tech/omarchy-sip-dialer) keeps the SIP command line, user services and Omarchy Shell widget together. It adds confirmed hang-up, separate incoming ringer outputs and volume, and a synthesized desk-phone ringtone.

The Audio drawer has selectors for call audio, ringer output and ringtone. Choose **System default (follow PipeWire)** to track the current system mic or speaker; if a pinned device is unavailable, the monitor falls back to the PipeWire default. Use **Test Ringer** to preview Desk Chirp or Soft Bell at the selected volume and output. Incoming calls ring on available built-in speakers and a headset by default at 65%. Enable STUN only if your provider supplies a working STUN server.

Open **Audio → Codec Priority** to reorder the codecs configured for your SIP account. New accounts offer G.722, G.711 A-law and G.711 μ-law in that order. Select **Apply (Restart SIP)** while idle to save the order and restart Baresip. Accounts using Baresip's automatic codec list display that setting in the panel.

For an existing dialler, run `./install.sh --upgrade` while idle. It preserves the SIP account, codec and STUN settings, selected devices and ringer preferences. It configures the monitor as the incoming ringtone player and restarts the dialler services.

Choose one of two ways. Both run the same `install.sh`.

### Option A: Installer (no AI agent)

```bash
git clone https://github.com/cloudservicesnz/omarchy-sip-dialer.git
cd omarchy-sip-dialer
./install.sh
```

The installer asks for each value. Press Enter to accept a default in `[brackets]`:

1. PBX / SIP server host (required)
2. Extension (default `10`)
3. Username (default: the extension)
4. Password (typed in without echoing)
5. Transport: `udp`, `tcp`, `tls`, or `wss` (default `udp`)
6. Port (default `5060`)
7. STUN server (optional, blank disables it)

When it finishes, it prints whether the PBX accepted registration. If it did not, the output shows the relevant log lines.

**sudo:** the installer runs `sudo pacman` if packages are missing, so run it in a terminal where you can type your password.

To script the install, give the values as flags and add `--non-interactive`:

```bash
./install.sh --non-interactive \
  --server pbx.example.com \
  --extension 100 \
  --username 100-user \
  --password 'YourSecretPass' \
  --transport tcp \
  --stun stun.example.com:3478
```

Run `./install.sh --help` for all options.

Values can't contain spaces, `;`, `<`, `>`, or double quotes. The installer rejects them, since baresip reads those characters as part of the account address.

Passing `--password` on the command line leaves it in your shell history and visible in the process list. Use the prompt if that matters.

### Option B: AI agent (`SKILL.md`)

The skill tells an AI coding agent to collect the SIP details, run `install.sh`, and check registration. It also covers the sudo step and troubleshooting. It is useful if you already work with an agent and want it to handle the setup.

1. Copy the skill to your agent's skills folder:
   ```bash
   mkdir -p ~/.agents/skills/omarchy-sip
   cp SKILL.md ~/.agents/skills/omarchy-sip/SKILL.md
   ```
2. Ask your agent: *"Set up the Omarchy SIP dialer on my system."*
3. The agent asks for your SIP details, runs the installer, and reports the registration result.

---

## After installing

- **Open the dialpad:** `SUPER + ALT + P`, or click the phone icon in the top bar.
- **Pick your microphone and speaker:** open the Audio drawer in the panel.
- **Dial from a terminal or `tel:` link:** `omarchy-dialer dial <number>` or `omarchy-dialer dial tel:...`. Clicking `tel:` links in browsers/apps also dials directly (`install.sh` registers `omarchy-dialer-tel.desktop` as the default `x-scheme-handler/tel` handler).
- **Check registration:** `omarchy-dialer status`.

If the top-bar icon doesn't show, run `omarchy-restart-shell`, or log out and back in.

### Keybindings & commands

| Action | Shortcut / Command |
| :--- | :--- |
| **Toggle dialpad** | `SUPER + ALT + P`, or click the top-bar icon |
| **Hang up active call** | Right-click the top-bar icon |
| **Dial from CLI** | `omarchy-dialer dial <number>` |
| **Hang up from CLI** | `omarchy-dialer hangup` |
| **Check registration** | `omarchy-dialer status` |
| **View engine logs** | `omarchy-dialer logs [-n 50]` |
| **List audio devices** | `omarchy-dialer devices` |
| **List speed dial entries** | `omarchy-dialer speed-dial list` |
| **Save speed dial entry** | `omarchy-dialer speed-dial save --name "Reception" --number 101 --expected-revision 0` |
| **Set BLF tenant domain** | `omarchy-dialer speed-dial set-domain --domain tenant.example.com --expected-revision 0` |
| **Switch output device** | `omarchy-dialer set-device --output "<device-name>"` |
| **Switch input device** | `omarchy-dialer set-device --input "<device-name>"` |

The keybinding is in `~/.config/hypr/bindings.lua`. Change or remove it there.

---

## Speed Dial & Optional BLF

Click **Speed Dial** in the dialpad header to expand the Speed Dial pane (beside the keypad on wide screens, or as a switchable view on narrow screens). Entries are stored per SIP account in `~/.config/omarchy/sip_speed_dial.json` (mode `0600`) and work for one-click dialing even without BLF installed. Type into the dialpad input to filter entries by name or number; when the search box is clear, entries are paginated at seven per page.

### Optional BLF setup (FusionPBX / FSPBX)

Standard installs only require the existing packages (`baresip`, `libpulse`, `jq`, `python`). To enable live Busy Lamp Field (`dialog` event subscriptions) for watched numeric extensions:

1. Build and install the optional native Baresip module on Arch Linux (requires `baresip`, `libre`, and `libxml2`, with `cmake` and `pkgconf` to build):
   ```bash
   cd native/blf
   makepkg -si
   ```
   This installs `omarchy_blf.so` into `/usr/lib/baresip/modules/`.
2. Enable it in `~/.baresip/config` and restart Baresip:
   ```bash
   ./install.sh --upgrade
   ```
   When `/usr/lib/baresip/modules/omarchy_blf.so` is present, `install.sh` adds a single managed `module_app omarchy_blf.so` line.
3. Open **Speed Dial → Domain**, confirm your PBX tenant domain, and toggle **BLF Watch: On** on numeric extension entries. Changing the tenant domain clears existing watch opt-ins.

### Understanding `Unknown` BLF status

Watched extensions display **Unknown** whenever live state cannot be verified, including:

- The optional `omarchy_blf.so` module is not installed or Baresip is not registered.
- The runtime snapshot (`$XDG_RUNTIME_DIR/omarchy-dialer/blf.json`) is missing, has a heartbeat older than 5 seconds, or does not match the active SIP account, tenant domain, or speed dial revision.
- A watched extension's subscription is pending, denied by PBX policy, expired past its advertised lease, or received malformed/mismatched `dialog-info+xml`.

`Free` means the PBX reported a coherent dialog snapshot with no active dialogs.

### PBX interoperability notes (FusionPBX / FSPBX)

`SUBSCRIBE` requests use the registered account's AOR for `From` and `Contact`, while the `Request-URI` targets `sip:<extension>@<tenant-domain>` (routed via the configured outbound proxy or PBX host/port/transport). Verify Sofia presence management and subscription policy on your FusionPBX or FSPBX test tenant—including distinct extension vs. auth-username accounts and identical extension numbers across tenants—before relying on BLF in production.

### Rebuilding after package upgrades

Because `omarchy_blf.so` links directly against `libbaresip.so`, `libre.so`, and `libxml2.so`, rebuild and reinstall `native/blf/PKGBUILD` (`makepkg -sif`) whenever Arch upgrades those packages to a new ABI version, then restart `baresip.service`.

---

## Uninstall

```bash
./uninstall.sh
```

This stops the services and removes the CLI, widget, launcher entry, `tel:` scheme handler entry, top-bar placement, and keybinding. It asks before deleting your SIP settings (`~/.baresip` and `~/.config/omarchy/sip*.json`, including `sip_speed_dial.json` and `$XDG_RUNTIME_DIR/omarchy-dialer/blf.json`). Keeping settings preserves `sip_speed_dial.json`. It leaves the pacman packages installed.

---

## Troubleshooting

- **Not registered:** `omarchy-dialer status`, then `journalctl --user -u baresip.service -n 50 --no-pager`. Check the password, transport, and port first. At startup, `baresip.service` waits up to 30s for a default route before launching. While idle, the monitor restarts `baresip.service` after network/VPN route changes and after suspend/resume (even if the IP is unchanged).
- **Connected but no audio (`0 bit/s RX`):** the NAT modules must load before `account.so`. The shipped config already does this. Don't reorder `config/baresip.config.template`.
- **Widget not in the bar:** run `omarchy-shell shell rescanPlugins`, then `omarchy-plugin-enable <user>.dialer right --index 0`.
- **Updating an existing install:** use `./install.sh --upgrade` to retain account and audio settings.

---

## Development notes

- `install.sh` is the source of truth for setup. The skill calls it rather than repeating its steps.
- Omarchy plugin IDs can't use the `omarchy.*` namespace, so the widget is installed as `<user>.dialer`.

---

## License

MIT License. See [LICENSE](LICENSE) for details.
