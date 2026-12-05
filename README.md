<p align="center">
  <img src="docs/trailer.webp" alt="Alyx Multiplayer trailer: two players together in Half-Life: Alyx" width="100%">
</p>

# [WIP] Alyx Multiplayer (VR-First Fork)

> **Work in Progress:** This repository is a VR-first fork of [`Requiem-Software/AlyxMP`](https://github.com/Requiem-Software/AlyxMP) (GPL-3.0).  
> VR-first features are verified against the offline Lua 5.4 / C# test suite and single-PC `hlvr.exe` VConsole tests; full two-headset live playtesting is still pending.

Play Half-Life: Alyx with your friends. One of you hosts, the others join, and you play through the story
together. Works with a VR headset, or with mouse and keyboard thanks to [HLA NoVR](https://github.com/HLANoVR/HLA-NoVR).

**[Download the latest version (v1.0.0)](https://github.com/nkanf-dev/AlyxMP/releases/latest)** (Windows, free)

## VR-First Fork Additions (Implemented in Source, Pending Full Two-Headset Playtest)

- **VR 6DoF Hand & Head Sync (`Proto 5`):** Streams left/right VR glove poses (`GetVRHand` + `hlvr_prop_renderable_glove`) at 20 Hz over batched `amp_h` commands, preserves full HMD pitch/yaw/roll (`SetGraphLookTarget`), attaches weapons directly to active VR hands, and defaults to solid full Alyx body + VR gloves with adjustable body opacity (`vralpha`, 0–100%) or headset + gloves only (`vrbody`).
- **Held Tools, Throwables & Weapon Upgrades:** Renders remote multitool (`alyx_tool`), frag/Xen grenades, health pen, flashlight, VR SMG (`vr_ipistol`), secondary off-hand items (`offItem`), and bought pistol/shotgun/SMG upgrade attachments (`upFlags`).
- **Native VR Physics Grab, Gravity Gloves & Combat:** Tracks `item_pickup`, `item_released`, and `grabbity_glove_pull`/`catch` so VR-held items stay owned instead of dropping after 0.6s; renders live `env_beam` gravity-glove pull tethers (`gg`) and active pistol/shotgun/SMG laser sights; enables VR bullet tracers (`TraceLine` along gun hand) and VR reload animations.
- **World-Space Co-op Pin (`pn`):** Marks enemies, items, doors, or terrain for 10 seconds with a through-wall Panorama tag, vertical `env_beam`, and spatial chime. In VR, hold off-hand Trigger/Grip and press off-hand `X/A` while empty-handed (with haptic pulse confirmation); in NoVR, press **Middle Mouse (`MOUSE3`)**.
- **Campaign & Session Reliability:** Adds Jeff (`npc_zombie_blind`) and `npc_strider` to hostile AI tracking, two-stage enemy death ragdoll sync (`npc_ragdoll_created` -> `rg`), shared resin pickups (`rs` via `hlvr_addresources`), a 90s adjacent scripted cutscene grace window (Chapter 1 & ending), immediate release for slow clients after 75s holds, `save_clear_subdirectory` on leave, journal reset on host reload, and launcher checkboxes for overlays/VR options.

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
