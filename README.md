<p align="center">
  <img src="docs/trailer.webp" alt="Alyx Multiplayer trailer: two players together in Half-Life: Alyx" width="100%">
</p>

# Alyx Multiplayer (`v1.1.0`)

Play **Half-Life: Alyx** online in co-op with friends — with full VR support (including mixed VR + desktop sessions) or with mouse and keyboard via [HLA NoVR](https://github.com/HLANoVR/HLA-NoVR). Forked from [`Requiem-Software/AlyxMP`](https://github.com/Requiem-Software/AlyxMP) (GPL-3.0).

**[Download AlyxMP v1.1.0](https://github.com/nkanf-dev/AlyxMP/releases/latest)** *(Windows, free)*

---

## Features (`v1.1.0`, `Proto 6`)

- **Full VR Body, Arm IK & Head Tracking:** Synced 6DoF VR hand poses drive Alyx's arms via two-bone IK and smooth vector head tracking, with adjustable body opacity (or floating headset + gloves mode), weapon upgrades, reload sounds/animations, and off-hand aimed VR flashlights.
- **3-Page In-VR Control Panel:** Open `ACTIONS`, `SETTINGS`, and `CO-OP & TOSS` inside your headset via the Game Menu, wrist glance (trigger, double-look, or gaze dwell), or `/panel`. Point with the hand laser or gaze to trigger actions, toggle overlays, or toss ammo and health without removing your headset.
- **3D Positional Opus Voice Chat:** Built-in opt-in 48 kHz voice chat with 3D spatial distance fade and panning, automatic UDP/TCP fallback, persistent audio device name matching across headset reconnects, mic loopback `Test`, `Voice Settings` (`Cfg`: output device, push-to-talk key, VAD, mic gain, bitrate, radio mode), and `[MIC]` nametag badges.
- **L4D2-Style Co-op, Revives & Item Sharing:** Fatal hits enter a 30s downed bleedout where teammates can revive you (with a 3D progress bar), touch-heal you (`+30 HP`), or where you can self-revive using a Health Pen; bled-out survivors respawn beside a living teammate after 20s unless the whole squad wipes. Pull clips, pens, or grenades (including armed grenades and Xen grenades) from your VR backpack or wrist pockets to throw them to teammates, or use `/toss`.
- **Health & Crafting Station Sync:** Coordinates wall health chargers and Combine crafting stations across players without blocking anyone's healing or resin upgrades.
- **Squad Tools & Anti-Softlock:** Includes smart context pings, `/rally` beacons, `/gather`, `/unstuck`, death-loop protection, `[BARNACLE! SHOOT IT!]` rescue beacons, Combine boss killfeed alerts, and cheat-free shared resin pickups.
- **Multiplayer Console:** Built-in `CONSOLE` window showing live player HP/downed/dead status pills, pings, mic meter, log filters, quick co-op buttons, slash commands, and direct game console passthrough.

---

## Screenshots

<table>
  <tr>
    <td align="center" width="50%">
      <img src="docs/ik_avatar.webp" alt="Full Alyx VR body with Two-Bone Arm IK, head LookAt, and live HP nametag" width="100%"><br>
      <sub><b>VR Body IK &amp; Health Nametags</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/vr_panel.webp" alt="3-page In-VR world-space control panel" width="100%"><br>
      <sub><b>In-VR Control Panel</b></sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="50%">
      <img src="docs/coop_revive.webp" alt="3D co-op revive progress bar above downed teammate" width="100%"><br>
      <sub><b>Co-op Revive Progress</b></sub>
    </td>
    <td align="center" width="50%">
      <img src="docs/console.webp" alt="AlyxMP Multiplayer Console with player HP pills, voice meter, filters, and command input" width="100%"><br>
      <sub><b>Multiplayer Console &amp; Voice Telemetry</b></sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/launcher.webp" alt="AlyxMP v1.1.0 Launcher" width="72%"><br>
  <sub><b>AlyxMP v1.1.0 Launcher</b></sub>
</p>

---

## Install

1. Download and run `AlyxMP-Setup.exe`. If Windows SmartScreen prompts you, click **More info → Run anyway**.
2. Playing without a headset? Leave **Install HLA NoVR** checked.
3. Click **Install**, then **Play**. Next time, launch **Alyx Multiplayer** from the Start menu.

Everyone in a session needs the same version of Alyx MP. SteamVR must be installed, even when playing in NoVR mode.

---

## Play together

- **Host:** Enter your name, click **Start hosting**, and share the join address shown in the launcher.
- **Join:** Enter your name, paste the host's address, and click **Join**.

The launcher starts Half-Life: Alyx automatically and syncs you into the host's world. For internet play, forward TCP port `27420` (or enable UPnP in the launcher), or connect over a VPN such as Tailscale or ZeroTier.

---

## Controls & Commands

### VR
- **In-VR Panel:** Press the **Game Menu** button, glance at your off-hand wrist strip (`Trigger`, double-look, or hold gaze for 1.35s), or type `/panel`.
- **Context Ping:** Hold **Grip** or **Trigger** with an empty off-hand and press **A / X**.
- **Share Items:** Pull ammo clips from over your shoulder or Health Pens/grenades from your wrist pockets and toss them to teammates.
- **Revive / Heal:** Stand near and look at or reach toward a downed teammate to revive (`1.8s` faster when holding a Health Pen), or touch an injured teammate with a Health Pen to heal.

### NoVR (Mouse & Keyboard)
- **Chat:** `Y` (also supports `/` commands)
- **Settings Menu:** `ESC`
- **Context Ping:** `Middle Mouse` (`MOUSE3`)
- **Rotate Carried Object:** Hold **Right Mouse** and move the mouse (`E` to drop)

### Slash Commands *(in-game chat or launcher Console)*
| Command | Action |
| :--- | :--- |
| `/tp <player>` / `/tp <player> to <player>` | Teleport yourself or (host) any player |
| `/rally` | Place an 18s squad rally beacon at your position |
| `/gather` | *(Host)* Teleport same-map teammates to you |
| `/toss <pistol\|shotgun\|smg\|health\|grenade\|xen>` | Spawn and toss a shared item in front of you |
| `/panel [open\|close\|toggle]` | Toggle or control the in-VR panel |
| `/unstuck` / `/stuck` | Nudge out of stuck geometry / resync into host's world |
| `/save` / `/resync` | Save co-op game / resync world state |
| `/checkpoint` / `/map <level>` | *(Host)* Reload autosave or switch chapter for everyone |
| `/give <multitool\|flashlight\|pistol\|shotgun\|smg>` | *(Host)* Grant gear |
| `/ping` / `/kick <player>` | Show player pings / *(Host)* disconnect a player |

---

## Good to know

- The host runs enemy AI and saves the shared world every 5 minutes and on every level change.
- Everyone on the same level must enter the exit loading zone together to transition to the next map.
- Updates can be checked in the launcher via **update log** (with optional automatic updates) and are verified against GitHub SHA-256 checksums before running.
- To uninstall, run `AlyxMP-Setup.exe` and click **Uninstall** (your Half-Life: Alyx saves are preserved).

---

## Is it safe?

Because `AlyxMP-Setup.exe` and `AlyxMP.exe` are unsigned community builds that embed mod files, download NoVR/updates from GitHub, and hook game input for the NoVR `ESC` settings menu ([MenuKeys.cs](src/Launcher/MenuKeys.cs)) and update integrity checks ([Updater.cs](src/Launcher/Updater.cs)), some antivirus tools may warn on first run. All source code is open in this repository, and you can verify your download against the SHA-256 hash on the [releases page](https://github.com/nkanf-dev/AlyxMP/releases):

```powershell
Get-FileHash AlyxMP-Setup.exe
```

---

## Build from source

Install the **.NET 8 SDK**, then run:

```powershell
.uild.ps1
.	ests
un.ps1
```

The compiled installer is output to `dist\AlyxMP-Setup.exe`.

---

Fan-made and not affiliated with Valve. Forked from [Requiem-Software/AlyxMP](https://github.com/Requiem-Software/AlyxMP); [HLA NoVR](https://github.com/HLANoVR/HLA-NoVR) is licensed under GPL-3.0.
