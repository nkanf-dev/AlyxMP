<p align="center">
  <img src="docs/trailer.webp" alt="Alyx Multiplayer trailer: two players together in Half-Life: Alyx" width="100%">
</p>

# [WIP] Alyx Multiplayer (VR-First Fork)

> **Work in Progress:** This repository is a VR-first fork of [`Requiem-Software/AlyxMP`](https://github.com/Requiem-Software/AlyxMP) (GPL-3.0).  
> VR-first features are verified against the offline Lua 5.4 / C# test suite and single-PC `hlvr.exe` VConsole tests; full two-headset live playtesting is still pending.

Play Half-Life: Alyx with your friends. One of you hosts, the others join, and you play through the story
together. Works with a VR headset, or with mouse and keyboard thanks to [HLA NoVR](https://github.com/HLANoVR/HLA-NoVR).

**[Download the latest version (v1.10.0)](https://github.com/nkanf-dev/AlyxMP/releases/latest)** (Windows, free)

## VR-First & Co-op Additions (`v1.10.0`, `Proto 6`)

- **Native Two-Bone Arm IK & Head LookAt (`alyxmp_avatar.vanmgrph_c` + `avatar.vmdl_c`):** Rebuilt Source 2 animgraph and skeleton IK chains (`ik_left_arm`, `ik_right_arm`) drive Alyx's full arms directly to synced VR hand poses (`v_ik_l`, `v_ik_r`) while `v_look` rotates her head smoothly (`0.0 deg` tracking error), automatically hiding redundant floating gloves at full body opacity while keeping headset + gloves mode (`vrbody = 0`) and NoVR animations intact, and aiming remote VR flashlights (`hlvr_flashlight_attachment`) directly along the off-hand glove.
- **In-VR World-Space Panel (`vrpanel.lua` + `alyxmp_panel.vxml_c`):** Open a 3-page Panorama VR panel directly inside the headset (`ACTIONS 1/3`, `SETTINGS 2/3`, `CO-OP 3/3`) (via Game Menu, wrist double-look / wrist-gaze+trigger, or `/panel`) with VR hand laser pointer, gaze dwell, and haptics—trigger `Resync World`, `Save Co-op`, `Unstuck`, `TP to Host`, `Voice Mute`, `Leave`, and toggle all overlays/co-op switches without taking off the HMD.
- **Positional Opus Voice Chat (`VoiceEngine.cs`):** Opt-in 48 kHz mono Opus voice (`Concentus`, embedded single-file with zero external DLLs) featuring WinMM capture/playback, hot-unplug watchdog, 3D inverse-distance rolloff & stereo panning from synced HMD poses, automatic 2.5s UDP -> TCP relay fallback (works across TCP-only `frpc` tunnels), live mic loopback `Test` button, full audio `Cfg` dialog (VR headset output device, custom PTT key, VAD sensitivity, mic gain, bitrate, radio mode), and live `[MIC]`, `[42%]` low-HP, and `[DOWN 28s]` bleedout badges above player nametags.
- **Dedicated Multiplayer Console (`MpConsoleForm.cs`):** Live color-coded log & telemetry console (`HOST/CLIENT`, map, pings, mic meter), category filters (`All`, `Net/Sync`, `Game/Mod`, `Voice`, `Errors`), quick action buttons (`Resync`, `Save`, `Checkpoint`, `Unstuck`, `Rally Flare`, `Copy Diagnostics`), live teammate HP/Downed/Dead status pills, slash commands (`/tp`, `/unstuck`, `/stuck`, `/rally`, `/gather`, `/toss`, `/panel`, `/map`, `/ping`, `/kick`, `/checkpoint`, `/give`, `/resync`, `/save`), and raw Source 2 console passthrough.
- **L4D2-Style Co-op Revive, Squad Rally, Physical Ammo Sharing & Barnacle Rescue (`coop.lua`):** Fatal drops (`hp <= 15` or `buddha`) enter a 30s downed bleedout with `player_speedmod` + damage shield so teammates can revive you (`2.5s` gaze/hand, `1.8s` with a health pen, or self-revive by stabbing a health pen) or touch-heal (`+30 HP`), auto-respawning bled-out survivors near a living teammate after 20s if someone clutches, and reloading the last checkpoint on full team wipe. Pull clips from your VR backpack or pens/grenades from your wrist pocket and throw them physically to teammates (including armed grenades via `ArmGrenade` and `/toss`), plus a 3D in-world revive progress bar, drop 18s `[RALLY HERE]` squad beacons (`/rally`), summon teammates (`/gather`), and see `[BARNACLE! SHOOT IT!]` rescue beacons.
- **Health & Crafting Station Sync (`stations.lua`):** Syncs `item_healthcharger` open/vial/in-use cues and `prop_hlvr_crafting_station` unlock/busy state without ever locking out teammates' local healing or independent resin upgrades.
- **Anti-Softlock, Smart Pins & Session QoL (`assist.lua` + `Session.cs`):** 3-stage `TraceHull` + VR `GetHMDAnchor()` `/unstuck`, death-loop guard, smart context pins (`enemy`, `resin`, `ammo`, `health`, `weapon`, `door`), heavy/boss takedown squad callouts, cheat-free `sv_cheats 0` shared resin (`info_hlvr_equip_player`), automatic client reconnect, crash `.mdmp` auto-diagnostics, and recent join address history dropdown.

*(Upstream stable releases live at [`Requiem-Software/AlyxMP/releases`](https://github.com/Requiem-Software/AlyxMP/releases).)*

## Install

1. Run `AlyxMP-Setup.exe`. If Windows warns you, click **More info → Run anyway**.
2. Want to play without VR? Leave **Install HLA NoVR** ticked.
3. Click **Install**, then **Play**. Next time, open *Alyx Multiplayer* from the Start menu.

Everyone needs the same version of Alyx MP. SteamVR has to be installed, even without a headset.

## Play together

- **Host:** type your name, click **Start hosting** and send your friends the address it shows.
- **Join:** type your name, paste the host's address and click **Join**.

The game starts on its own and puts you right next to the host. If your friends can't connect, the host
needs to open TCP port 27420 on their router, or you can all use a VPN like Tailscale.

## In the game

- **Y** to chat, **ESC** for settings.
- A dot in your crosshair means you can use what you're looking at.
- Carrying something? Hold the **right mouse button** and move the mouse to turn it. **E** drops it.
- You see each other as Alyx, with your names above your heads.
- Doors, puzzles, items, enemies and story moments are shared, so you're always in the same world.
- To move on to the next level, everyone has to stand in the loading zone at the exit.
- If you die, you come back next to the host. If something looks out of sync, click **Resync my world**.
- The game saves every 5 minutes and after every level change.

## Good to know

- Enemies are run by the host's game: everyone sees them in the same place, going after the same player,
  with the same health, and they die for everyone at once.
- Alyx MP adds a few small things to NoVR: a new HUD, auto reload and one line in its
  interaction script. Uninstalling removes them.
- The launcher tells you when there's a new version: click **Update** at the top, or tick
  **Update automatically** under *update log*.
- To uninstall, run `AlyxMP-Setup.exe` again and click **Uninstall**. Your saves stay where they are.

## Is it safe?

Some virus scanners and online sandboxes flag Alyx MP. It isn't a virus, but the installer isn't
signed, and a few things it really does look suspicious to them:

- **The keyboard:** so ESC can open the settings menu, the launcher listens to the keyboard while
  you're in a level without VR. Keys pressed outside the game go straight through, and nothing you
  type is saved or sent. See [MenuKeys.cs](src/Launcher/MenuKeys.cs).
- **Downloads:** the installer can download HLA NoVR from its GitHub page, and the launcher gets
  updates from this page's releases. It checks each update against GitHub's SHA-256 before running
  it. See [Updater.cs](src/Launcher/Updater.cs).
- **Files inside the installer:** the launcher and the mod's files are packed into
  `AlyxMP-Setup.exe`, which scanners can mistake for a hidden payload.

All the code is here, so you can read it or build it yourself. To check that your installer is the
real one, compare its hash with the `sha256` next to the file on the
[releases page](https://github.com/nkanf-dev/AlyxMP/releases):

```powershell
Get-FileHash AlyxMP-Setup.exe
```

## Build it yourself

Install the .NET 8 SDK, then build and run the offline contract & Lua 5.4 VScript verification suite:

```powershell
.\build.ps1
.\tests\run.ps1
```

The installer lands in `dist\AlyxMP-Setup.exe`.

---

Fan-made and not affiliated with Valve. Forked from [Requiem-Software/AlyxMP](https://github.com/Requiem-Software/AlyxMP); HLA NoVR is made by the NoVR team (GPL-3.0).
