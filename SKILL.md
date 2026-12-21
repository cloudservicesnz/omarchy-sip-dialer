---
name: omarchy-sip
description: >
  Install, configure, troubleshoot, and remove the SIP softphone dialer for Omarchy Linux:
  baresip engine, top-bar phone widget, dialer CLI, and keybinding.
  Use when the user wants to set up VoIP/SIP calling, a phone dialer or softphone on Omarchy,
  or to change SIP credentials, fix registration, or uninstall it.
  Triggers: SIP, VoIP, softphone, dialer, baresip, phone call, PBX, asterisk, freepbx,
  phone dialpad, omarchy-dialer.
---

# Omarchy SIP Dialer Skill

This skill installs and maintains the dialer by running the repository's own scripts.
`install.sh` does all the work. This file covers how to drive it, what it needs from the
user, and how to check that it worked. Do not rebuild its steps by hand.

Work from the repository root, the directory that contains `install.sh`.

---

## 1. Check for an existing installation

If the dialler is already installed, run `./install.sh --upgrade` while idle. The existing account, audio and network preferences are used. For a new installation, have the user enter the SIP password privately at the local installer prompt.

### New SIP account details

Use the SIP settings supplied by the user or their provider.

| Value | Flag | Required | Default |
| :--- | :--- | :--- | :--- |
| PBX / SIP server host or IP | `--server` | yes | none |
| Extension | `--extension` | no | `10` |
| Auth username | `--username` | no | the extension |
| Password | local hidden prompt | yes | none |
| Transport: udp, tcp, or tls | `--transport` | no | `udp` |
| Port | `--port` | no | `5060` |
| STUN server, host:port | `--stun` | no | disabled |

Ask for the server, extension, username and transport. Ask whether the provider supplies a STUN server.
If the user's PBX gives the port, ask for it too.

Two constraints to tell the user about:
- Passwords and other values cannot contain spaces, `;`, `<`, `>`, or double quotes. The
  installer rejects them.
- Have the user type the password into the local hidden prompt.

## 2. Run the installer

Run `./install.sh` in a terminal in the Omarchy desktop session. Non-secret options
can be passed as flags and values that are missing will be prompted for.

Add `--stun host:port` only if the user gave one. Otherwise the installer disables STUN.

What the installer does, so you can explain it:
1. Installs missing packages with `sudo pacman` (`baresip`, `libpulse`, `jq`, `python`).
2. Installs the `omarchy-dialer` CLI to `~/.local/bin/` and writes the baresip config to `~/.baresip/`.
3. Writes `~/.config/omarchy/sip.json` and the widget to `~/.config/omarchy/plugins/<user>.dialer/`.
4. Enables and restarts the `baresip` and `omarchy-dialer-monitor` user services.
5. Places the widget in the top bar with `omarchy-plugin-enable`, and adds `SUPER + ALT + P` to `~/.config/hypr/bindings.lua`.
6. Waits up to 20 seconds for PBX registration and reports the result.

Use `./install.sh --upgrade` for subsequent updates.

### sudo needs a real terminal

The `sudo pacman` step asks for the user's password. You cannot type it, and this session
has no terminal for it. If `baresip` is missing, the installer fails with
`sudo: a terminal is required`. Do not ask the user for their sudo password. Tell them to run
this in their own terminal, outside the agent session:

```bash
sudo pacman -S --needed baresip libpulse
```

Once it finishes, run the installer again. It skips packages that are already installed.

---

## 3. Verify

Run these and report the actual output:

1. `~/.local/bin/omarchy-dialer status`: expect `"registered": true` and `"state": "idle"`.
2. If registration is false, read the log with `journalctl --user -u baresip.service -n 50 --no-pager`.
   Common causes are a wrong password, wrong transport or port, or a server that is unreachable from the network.
3. `hyprctl binds | grep "SIP Softphone"`: the keybinding is loaded.
4. `jq '.bar.layout.right' ~/.config/omarchy/shell.json`: the list includes `<user>.dialer`.

The top-bar icon appears right after install. If it does not, have the user log out and back in.

Test a call only with the user's agreement. `omarchy-dialer dial <number>` places a real call.

---

## 4. Troubleshooting

- **Registered but no two-way audio (0 bit/s RX):** baresip loaded `account.so` before the
  NAT modules. The shipped `config/baresip.config.template` has the correct order
  (`stun.so`, `turn.so`, `ice.so` before `account.so`). If someone edited it, restore that order.
- **Widget missing from the bar:** run `omarchy-shell shell rescanPlugins`, then
  `omarchy-plugin-enable <user>.dialer right --index 0`. If that fails, run `omarchy-restart-shell`.
- **Plugin ID rule:** Omarchy rejects plugin IDs in the `omarchy.*` namespace. The installer uses `<user>.dialer`. Keep it that way.
- **Audio device names:** baresip uses the `pulse` driver. Do not pass `pulse,default`
  to `/ausrc` or `/auplay`. Use `pulse` alone, or the full PipeWire node name. The in-app
  Audio drawer and `omarchy-dialer set-device` handle this.

---

## 5. Uninstall

```bash
./uninstall.sh
```

It asks whether to delete the SIP settings. It leaves the pacman packages installed.
