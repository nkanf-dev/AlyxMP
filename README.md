<p align="center">
  <img src="docs/trailer.webp" alt="Alyx Multiplayer trailer: two players together in Half-Life: Alyx" width="100%">
</p>

# [WIP] Alyx Multiplayer (VR-First Fork)

> **Work in Progress:** This repository is an active VR-first fork of [`Requiem-Software/AlyxMP`](https://github.com/Requiem-Software/AlyxMP) (GPL-3.0).  
> It is currently under active development and has not published release binaries yet — see **Build it yourself** below if you want to test from source.

Play Half-Life: Alyx with your friends. One of you hosts, the others join, and you play through the story
together. Works with a VR headset, or with mouse and keyboard thanks to [HLA NoVR](https://github.com/HLANoVR/HLA-NoVR).

## Fork Goals (In Progress)

- **VR 6DoF Hand & Head Sync:** Track left/right VR gloves (`GetVRHand`) and full HMD pitch/yaw/roll so VR players see each other wave, gesture, aim, and hold weapons naturally.
- **Native VR Physics Grab & Gravity Gloves:** Track `item_pickup` / `item_released` / `grabbity_glove_pull` events so carried objects do not drop after 0.6s or get stolen by remote audits.
- **VR Combat & Campaign Parity:** Enable VR weapon tracers, physical reload animations, laser-sight sync, shared resin drops, and full hostile AI tracking for Jeff (`npc_zombie_blind`) and `npc_strider`.
- **Launcher & Session Reliability:** Expose overlay/VR display switches in the desktop launcher UI, resolve slow-client 75s level-load hold deadlocks, clear client save subdirectories on leave, and reset host replay journals on same-map reload.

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

Install the .NET SDK, run `build.ps1`, and the installer lands in `dist/`.

---

Fan-made and not affiliated with Valve. Forked from [Requiem-Software/AlyxMP](https://github.com/Requiem-Software/AlyxMP); HLA NoVR is made by the NoVR team (GPL-3.0).
