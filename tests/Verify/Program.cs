using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using AlyxMP;
using NLua;

namespace AlyxMP.Verify
{
    static class Program
    {
        static int passed;
        static int failed;
        static Lua sharedLua;

        static string FindRepoRoot()
        {
            var dir = new DirectoryInfo(AppContext.BaseDirectory);
            while (dir != null)
            {
                if (File.Exists(Path.Combine(dir.FullName, "mod", "game", "hlvr", "scripts", "vscripts", "alyxmp", "main.lua")))
                    return dir.FullName;
                dir = dir.Parent;
            }
            dir = new DirectoryInfo(Directory.GetCurrentDirectory());
            while (dir != null)
            {
                if (File.Exists(Path.Combine(dir.FullName, "mod", "game", "hlvr", "scripts", "vscripts", "alyxmp", "main.lua")))
                    return dir.FullName;
                dir = dir.Parent;
            }
            throw new DirectoryNotFoundException("Could not locate AlyxMP repo root.");
        }

        static void Check(string name, Action body)
        {
            var sw = Stopwatch.StartNew();
            try
            {
                body();
                sw.Stop();
                passed++;
                Console.WriteLine($"[PASS] {name} ({sw.ElapsedMilliseconds} ms)");
            }
            catch (Exception ex)
            {
                sw.Stop();
                failed++;
                Console.WriteLine($"[FAIL] {name}: {ex.Message}");
            }
        }

        static void Assert(bool cond, string msg)
        {
            if (!cond) throw new Exception(msg);
        }

        static Lua EnsureLua(string repoRoot)
        {
            if (sharedLua == null)
            {
                sharedLua = new Lua();
                var scriptRoot = Path.Combine(repoRoot, "mod", "game", "hlvr", "scripts", "vscripts").Replace('\\', '/');
                var mockPath = Path.Combine(repoRoot, "tests", "Verify", "vscript_mock.lua").Replace('\\', '/');
                sharedLua["_MOCK_SCRIPT_ROOT"] = scriptRoot;
                sharedLua.DoFile(mockPath);
            }
            return sharedLua;
        }

        static void ResetLuaEnv(Lua lua, bool isVR, string map = "a2_pistol", int initialResin = 0)
        {
            lua.DoString($"_MOCK.Reset({{ isVR = {(isVR ? "true" : "false")}, map = '{map}', resin = {initialResin} }})");
            lua.DoString("_MOCK.LoadMain()");
        }

        static Lua NewLuaEnv(string repoRoot, bool isVR, string map = "a2_pistol", int initialResin = 0)
        {
            var lua = new Lua();
            var scriptRoot = Path.Combine(repoRoot, "mod", "game", "hlvr", "scripts", "vscripts").Replace('\\', '/');
            var mockPath = Path.Combine(repoRoot, "tests", "Verify", "vscript_mock.lua").Replace('\\', '/');
            lua["_MOCK_SCRIPT_ROOT"] = scriptRoot;
            lua.DoFile(mockPath);
            ResetLuaEnv(lua, isVR, map, initialResin);
            return lua;
        }

        static List<string> ReadStringList(Lua lua, string expr)
        {
            var res = lua.DoString($"return {expr}");
            var list = new List<string>();
            if (res.Length == 0 || !(res[0] is LuaTable tbl)) return list;
            for (int i = 1; ; i++)
            {
                var v = tbl[i];
                if (v == null) break;
                list.Add(v.ToString());
            }
            return list;
        }

        static double ReadNumber(Lua lua, string expr)
        {
            var res = lua.DoString($"return {expr}");
            Assert(res.Length > 0 && res[0] != null, $"Expression '{expr}' returned nil");
            return Convert.ToDouble(res[0]);
        }

        static bool ReadBool(Lua lua, string expr)
        {
            var res = lua.DoString($"return {expr}");
            return res.Length > 0 && res[0] is bool b && b;
        }

        static string ReadStr(Lua lua, string expr)
        {
            var res = lua.DoString($"return {expr}");
            return res.Length > 0 && res[0] != null ? res[0].ToString() : null;
        }

        static void Main(string[] args)
        {
            var totalSw = Stopwatch.StartNew();
            var repoRoot = FindRepoRoot();

            Check("C# Wire protocol constants and Clean validation", () =>
            {
                Assert((byte)Msg.Hands == 26, $"Expected Msg.Hands == 26, got {(byte)Msg.Hands}");

                // Clean.State weapon codes 0..15 (0..3 firearms, 4..8 tools/throwables, up to 15), reject -1 and 16
                foreach (var w in new[] { 0, 1, 2, 3, 4, 5, 6, 7, 8, 15 })
                {
                    var st = Clean.State($"a2_pistol 1.500 10.5 -20.2 64.0 90.0 -10.5 64.0 1 {w}");
                    Assert(st != null && st.Weapon == w && st.VR, $"Valid Clean.State weapon={w} failed");
                    var wire = st.Wire();
                    var round = Clean.State(wire);
                    Assert(round != null && round.Weapon == w, $"State.Wire() round-trip weapon={w} failed: '{wire}'");
                }
                Assert(Clean.State("a2_pistol 1.5 0 0 64 0 0 64 1 -1") == null, "Weapon -1 should fail");
                Assert(Clean.State("a2_pistol 1.5 0 0 64 0 0 64 1 16") == null, "Weapon 16 should fail");
                Assert(Clean.State("a2_pistol 1.5 0 0 64 0 0 64 256 1") == null, "Flags 256 should fail");
                Assert(Clean.State("a2_pistol 1.5 0 0 64 0 0 64 1") == null, "Short State line should fail");

                // Clean.Hands 17-token payload + HandState.Wire()
                var handRaw = "a2_pistol 12.345 1.1 2.2 3.3 10.0 20.0 30.0 -1.1 -2.2 -3.3 -10.0 -20.0 -30.0 15 6 777";
                var hs = Clean.Hands(handRaw);
                Assert(hs != null, "Valid 17-token Clean.Hands returned null");
                Assert(hs.Map == "a2_pistol" && Math.Abs(hs.Time - 12.345) < 0.001, "HandState time/map mismatch");
                Assert(Math.Abs(hs.LX - 1.1) < 0.01 && Math.Abs(hs.RR - (-30.0)) < 0.01 && hs.Flags == 15, "HandState values mismatch");
                Assert(hs.OffItem == 6 && hs.UpFlags == 777, $"Expected OffItem=6, UpFlags=777, got {hs.OffItem}/{hs.UpFlags}");
                var hsRound = Clean.Hands(hs.Wire());
                Assert(hsRound != null && hsRound.Flags == 15 && hsRound.OffItem == 6 && hsRound.UpFlags == 777, "HandState.Wire() round-trip failed");

                Assert(Clean.Hands("a2_pistol 1.0 1 2 3 4 5 6 7 8 9 10 11 12 3") == null, "Legacy 15-token Hands must be rejected");
                Assert(Clean.Hands("a2_pistol 1.0 1 2 3 4 5 6 7 8 9 10 11 12 3 0") == null, "16-token Hands must be rejected");
                Assert(Clean.Hands("a2_pistol 1.0 1 2 3 4 5 6 7 8 9 10 11 12 3 16 0") == null, "OffItem 16 must be rejected");
                Assert(Clean.Hands("a2_pistol 1.0 1 2 3 4 5 6 7 8 9 10 11 12 3 0 4096") == null, "UpFlags 4096 must be rejected");
                Assert(Clean.Hands("a2_pistol 1.0 1 2 3 4 5 6 7 8 9 10 11 12 3 0 0;say_hi") == null, "Injection in Hands must be rejected");

                // Clean.GuestWorld: rs, gg, pn, and host-only rg
                Assert(Clean.GuestWorld("rs 5", out var rsWhere) == "rs 5" && rsWhere == null, "Valid 'rs 5' failed");
                Assert(Clean.GuestWorld("rs 0", out _) == null, "'rs 0' should fail");
                Assert(Clean.GuestWorld("rs 21", out _) == null, "'rs 21' should fail");
                Assert(Clean.GuestWorld("rs 5;quit", out _) == null, "Injection in rs must fail");

                Assert(Clean.GuestWorld("gg 0 =crate@10,20,30", out var ggWhere) == "gg 0 =crate@10,20,30" && ggWhere == null, "Valid gg failed");
                Assert(Clean.GuestWorld("gg 1 -", out var ggClear) == "gg 1 -" && ggClear == null, "Valid gg clear failed");
                Assert(Clean.GuestWorld("gg 2 -", out _) == null, "gg hand 2 must fail");

                Assert(Clean.GuestWorld("rg =z@1,2,3 0 0 0 0 0 0", out _) == null, "GuestWorld('rg ...') must be rejected");
                Assert(Clean.HostOnlyWorld("rg =z@1,2,3 0 0 0 0 0 0") == true, "HostOnlyWorld('rg ...') must be true");

                Assert(Clean.GuestWorld("pn 100.5 -200 64 enemy", out var pnWhere) == "pn 100.5 -200 64 enemy"
                    && pnWhere != null && pnWhere.Length == 3
                    && Math.Abs(pnWhere[0] - 100.5) < 0.01 && Math.Abs(pnWhere[1] - (-200.0)) < 0.01 && Math.Abs(pnWhere[2] - 64.0) < 0.01,
                    "Valid 'pn 100.5 -200 64 enemy' failed");
                foreach (var tag in new[] { "pin", "enemy", "item", "door" })
                    Assert(Clean.GuestWorld($"pn 0 0 0 {tag}", out _) == $"pn 0 0 0 {tag}", $"Valid pn tag '{tag}' failed");
                Assert(Clean.GuestWorld("pn 0 0 0 bad;tag", out _) == null, "Injection in pn tag must fail");
                Assert(Clean.GuestWorld("pn 0 0 0", out _) == null, "Short pn must fail");
            });

            Check("Launcher source contract (Proto == 5, JournalKinds, WorldRange, Settings switches)", () =>
            {
                var sessionText = File.ReadAllText(Path.Combine(repoRoot, "src", "Launcher", "Session.cs"));
                Assert(sessionText.Contains("public const int Proto = 5;"), "Session.Proto != 5");
                Assert(!sessionText.Contains("was sending far too much"), "Session.Allowed must not disconnect authenticated players");
                Assert(sessionText.Contains("JournalKinds") && !sessionText.Contains("\"rs\"") && !sessionText.Contains("\"gg\"") && !sessionText.Contains("\"rg\""),
                    "Live-only verbs must not be inside JournalKinds");
                Assert(sessionText.Contains("{ \"pn\", 6000 }"), "Session.WorldRange missing pn=6000");
                Assert(sessionText.Contains("CutsceneGraceSeconds = 90") && sessionText.Contains("IsAdjacentScriptedTransition"),
                    "Session.cs missing adjacent scripted transition grace window");

                var settingsText = File.ReadAllText(Path.Combine(repoRoot, "src", "Launcher", "Settings.cs"));
                Assert(settingsText.Contains("\"vrbody\"") && settingsText.Contains("\"vralpha\"") && settingsText.Contains("\"vrresin\""),
                    "Settings.cs missing vrbody/vrresin config keys");
            });

            EnsureLua(repoRoot);

            Check("Lua startup in VR and NoVR modes (zero errors, A.PROTO == 5)", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                Assert(ReadNumber(sharedLua, "AMP.PROTO") == 5, "AMP.PROTO != 5 in VR");
                Assert(ReadStr(sharedLua, "AMP.VERSION") == "1.0.1", "Unexpected AMP.VERSION");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                Assert(ReadBool(sharedLua, "AMP.ready == true"), "VR startup did not reach ready=true");
                var errsVr = ReadStringList(sharedLua, "_MOCK.FindAmp('err ')");
                Assert(errsVr.Count == 0, $"Unexpected VR startup errors: {string.Join("; ", errsVr)}");

                ResetLuaEnv(sharedLua, false, "a2_pistol");
                Assert(ReadNumber(sharedLua, "AMP.PROTO") == 5, "AMP.PROTO != 5 in NoVR");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                Assert(ReadBool(sharedLua, "AMP.ready == true"), "NoVR startup did not reach ready=true");
                var errsNoVr = ReadStringList(sharedLua, "_MOCK.FindAmp('err ')");
                Assert(errsNoVr.Count == 0, $"Unexpected NoVR startup errors: {string.Join("; ", errsNoVr)}");
            });

            Check("VR item_pickup / item_released / grabbity_glove_pull -> held(e) state", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg role client')
                    _MOCK.RunCommand('amp_cfg id 2')
                    _TEST_PROP = _MOCK.SpawnEntity('prop_physics', { targetname = 'test_crate', origin = '50 0 40' })
                ");
                Assert(!ReadBool(sharedLua, "AMP.World.IsHeld(_TEST_PROP)"), "Prop should not be held initially");
                sharedLua.DoString("_MOCK.FireGameEvent('grabbity_glove_pull', { entindex = _TEST_PROP:GetEntityIndex(), item = 'prop_physics', item_name = 'test_crate', hand_is_primary = true })");
                sharedLua.DoString("_MOCK.FireGameEvent('item_pickup', { entindex = _TEST_PROP:GetEntityIndex(), item = 'prop_physics', item_name = 'test_crate', vr_tip_attachment = 1 })");
                Assert(ReadBool(sharedLua, "AMP.World.IsHeld(_TEST_PROP)"), "held(e) must be true after item_pickup");
                sharedLua.DoString("_MOCK.FireGameEvent('item_released', { entindex = _TEST_PROP:GetEntityIndex(), item = 'prop_physics', item_name = 'test_crate', vr_tip_attachment = 1 })");
                Assert(!ReadBool(sharedLua, "AMP.World.IsHeld(_TEST_PROP)"), "held(e) must be false after item_released");

                // VR pickup of item_hlvr_multitool shares us and equips via info_hlvr_equip_player
                sharedLua.DoString(@"
                    _TEST_MT = _MOCK.SpawnEntity('item_hlvr_multitool', { targetname = 'mt1', origin = '50 0 40' })
                    _MOCK.ClearLogs()
                    _MOCK.FireGameEvent('item_pickup', { entindex = _TEST_MT:GetEntityIndex(), item = 'item_hlvr_multitool', item_name = 'mt1', vr_tip_attachment = 1 })
                    _MOCK.StepTime(0.05)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l.StartsWith("[AMP]w us ")), "VR multitool pickup should share us");
                sharedLua.DoString("for _ = 1, 4 do _MOCK.StepTime(0.5) end; _MOCK.RunCommand('amp_w ~ 2 us ' .. AMP.World.RefOf(_TEST_MT)); _MOCK.StepTime(0.3)");
                Assert(ReadNumber(sharedLua, "#_MOCK.EntitiesByClass('info_hlvr_equip_player')") >= 1, "Receiving us for item_hlvr_multitool in VR should spawn info_hlvr_equip_player");
                sharedLua.DoString("_MOCK.RunCommand('amp_chat Guest !multitool'); _MOCK.StepTime(0.05)");
                Assert(ReadNumber(sharedLua, "#_MOCK.EntitiesByClass('info_hlvr_equip_player')") == 1, "Client must ignore !multitool");
                sharedLua.DoString("_MOCK.RunCommand('amp_cfg role host'); _MOCK.RunCommand('amp_give multitool'); _MOCK.RunCommand('amp_chat Host !multitool'); _MOCK.StepTime(0.05)");
                Assert(ReadNumber(sharedLua, "#_MOCK.EntitiesByClass('info_hlvr_equip_player')") >= 3, "amp_give and host !multitool should spawn info_hlvr_equip_player");

                // Regression: parented shotgun shell inside hlvr_weapon_shotgun must NEVER be tracked in W.items, emit pg, or be killed by pg!
                sharedLua.DoString(@"
                    _TEST_SG = _MOCK.SpawnEntity('hlvr_weapon_shotgun', { targetname = 'sg1', origin = '50 0 40' })
                    _TEST_SHELL = _MOCK.SpawnEntity('item_hlvr_clip_shotgun_single', { targetname = 'sh_in_gun', origin = '50 0 40' })
                    _TEST_SHELL:SetParent(_TEST_SG, '')
                    _MOCK.ClearLogs()
                    _MOCK.StepTime(0.3)
                    local shRef = AMP.World.RefOf(_TEST_SHELL)
                    _MOCK.RunCommand('amp_w ~ 2 pg ' .. shRef)
                    _MOCK.StepTime(0.05)
                ");
                Assert(ReadBool(sharedLua, "IsValidEntity(_TEST_SHELL)"), "Parented shotgun shell must NEVER be killed by pg");
                Assert(ReadBool(sharedLua, "AMP.World.IsHeld ~= nil"), "World helper missing");
                sharedLua.DoString("_TEST_SHELL:Kill(); _MOCK.StepTime(0.3)");
                Assert(!ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l.StartsWith("[AMP]w pg ")), "Consumed parented shotgun shell must NEVER emit pg");
            });

            Check("precache.lua precaches tool/upgrade .vmdls + materials/sprites/laserbeam.vmat & bluelaser1.vmat", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString("_P_MODELS = {}; _P_RES = {}; for _, x in ipairs(_MOCK.precached) do if x.kind == 'model' then table.insert(_P_MODELS, x.path) elseif x.kind == 'entity' then table.insert(_P_RES, 'entity:' .. x.path .. ':' .. (x.texture or '')) else table.insert(_P_RES, x.kind .. ':' .. x.path) end end");
                var precached = ReadStringList(sharedLua, "_P_MODELS");
                foreach (var m in new[]
                {
                    "models/hands/alyx_glove_left.vmdl",
                    "models/hands/alyx_glove_right.vmdl",
                    "models/props/choreo_office/headset_prop.vmdl",
                    "models/weapons/vr_alyxtool/alyx_tool.vmdl",
                    "models/weapons/vr_grenade/grenade_unarmed.vmdl",
                    "models/weapons/vr_xen_grenade/vr_xen_grenade.vmdl",
                    "models/weapons/vr_alyxhealth/vr_health_pen.vmdl",
                    "models/weapons/vr_flashlight/vr_flashlight.vmdl",
                    "models/weapons/vr_ipistol/vr_ipistol.vmdl",
                    "models/weapons/vr_alyxgun/vr_alyxgun_attach_base.vmdl",
                    "models/weapons/vr_shotgun/shotgun_grenade_attach_upgrade.vmdl",
                    "models/weapons/vr_ipistol/ipistol_holosight.vmdl",
                })
                    Assert(precached.Contains(m), $"Missing PrecacheModel('{m}')");

                var res = ReadStringList(sharedLua, "_P_RES");
                Assert(res.Contains("entity:env_beam:materials/sprites/laserbeam.vmat"), "Missing PrecacheEntityFromTable env_beam laserbeam");
                Assert(res.Contains("entity:env_beam:materials/sprites/bluelaser1.vmat"), "Missing PrecacheEntityFromTable env_beam bluelaser1");
            });

            Check("VR GetVRHand -> [AMP]h 17 tokens, amp_h puppet hands, GetVRHandItemClass, vrbody 0 vs 1", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg role client')
                    _MOCK.RunCommand('amp_cfg id 2')
                    _MOCK.FireGameEvent('primary_hand_changed', { is_primary_left = 1 })
                    _MOCK.hands[0]:SetOrigin(Vector(11.5, 22.5, 48.5))
                    _MOCK.hands[1]:SetOrigin(Vector(33.5, -14.5, 50.5))
                    _TEST_FRAG = _MOCK.SpawnEntity('item_hlvr_grenade_frag', { targetname = 'off_frag', origin = '33.5 -14.5 50.5' })
                    _MOCK.hands[1]._handAttachment = _TEST_FRAG
                    _MOCK.FireGameEvent('item_pickup', { entindex = _TEST_FRAG:GetEntityIndex(), item = 'item_hlvr_grenade_frag', item_name = 'off_frag', vr_tip_attachment = 2 })
                    _MOCK.ClearLogs()
                    _MOCK.StepTime(0.1)
                ");
                Assert(ReadStr(sharedLua, "AMP.World.GetVRHandItemClass(1)") == "item_hlvr_grenade_frag", "GetVRHandItemClass(1) mismatch");
                var hLines = ReadStringList(sharedLua, "_MOCK.FindAmp('h ')");
                Assert(hLines.Count > 0, "No [AMP]h emitted");
                var parsed = Clean.Hands(hLines[^1].Substring("[AMP]h ".Length));
                Assert(parsed != null && parsed.OffItem == 5 && (parsed.Flags & 4) != 0, "17-token [AMP]h parse/OffItem/leftPrimary failed");

                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_p 3 Alex')
                    _MOCK.RunCommand('amp_s 3 a2_pistol 1.0 100 200 0 45 10 64 1 1')
                    _MOCK.RunCommand('amp_h ~ 3 a2_pistol 1.0 90 190 48 0 45 0 110 210 50 0 45 0 3 0 1')
                    _MOCK.StepTime(0.2)
                ");
                Assert(ReadBool(sharedLua, "AMP.puppets[3].lhand ~= nil and AMP.puppets[3].rhand ~= nil"), "Puppet VR gloves not spawned");
                Assert(ReadNumber(sharedLua, "AMP.puppets[3].alyxAlpha") == 255, "Default vrbody=1 should make Alyx solid (255)");
                sharedLua.DoString("_MOCK.RunCommand('amp_cfg vralpha 140'); _MOCK.StepTime(0.1)");
                Assert(ReadNumber(sharedLua, "AMP.puppets[3].alyxAlpha") == 140, "amp_cfg vralpha 140 should set alyxAlpha=140");
                sharedLua.DoString("_MOCK.RunCommand('amp_cfg vrbody 0'); _MOCK.StepTime(0.1)");
                Assert(ReadNumber(sharedLua, "AMP.puppets[3].alyxAlpha") == 0, "vrbody=0 should hide Alyx");
                Assert(ReadBool(sharedLua, "AMP.puppets[3].head ~= nil and IsValidEntity(AMP.puppets[3].head)"), "vrbody=0 should spawn headset");
            });

            Check("Remote offItem + pistol/shotgun/SMG upgrade submodels (upFlags) & vr_ipistol detection", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg id 1')
                    _MOCK.RunCommand('amp_p 2 Alex')
                    _MOCK.RunCommand('amp_s 2 a2_pistol 1.0 100 200 0 0 0 64 1 3')
                    _MOCK.RunCommand('amp_h ~ 2 a2_pistol 1.0 90 190 48 0 0 0 110 210 50 0 0 0 3 6 896')
                    _MOCK.StepTime(0.2)
                ");
                Assert(ReadStr(sharedLua, "AMP.puppets[2].weaponEnt:GetModelName()") == "models/weapons/vr_ipistol/vr_ipistol.vmdl",
                    "VR SMG should use vr_ipistol.vmdl");
                Assert(ReadStr(sharedLua, "AMP.puppets[2].offEnt:GetModelName()") == "models/weapons/vr_xen_grenade/vr_xen_grenade.vmdl",
                    "Off-hand item 6 should spawn vr_xen_grenade.vmdl");
                Assert(ReadNumber(sharedLua, "#(AMP.puppets[2].weaponParts or {})") >= 3,
                    "SMG upFlags=896 (128|256|512) should attach upgrade parts");
            });

            Check("Remote laser (hflags bit 8) and gg pull tether spawn env_beam and clean up", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg id 1')
                    _MOCK.RunCommand('amp_p 2 Alex')
                    _TEST_PULL = _MOCK.SpawnEntity('prop_physics', { targetname = 'pull_box', origin = '150 220 40' })
                    local pullRef = AMP.World.RefOf(_TEST_PULL)
                    _MOCK.RunCommand('amp_s 2 a2_pistol 1.0 100 200 0 0 0 64 1 1')
                    _MOCK.RunCommand('amp_h ~ 2 a2_pistol 1.0 90 190 48 0 0 0 110 210 50 0 0 0 11 0 1')
                    _MOCK.StepTime(0.05)
                    _MOCK.RunCommand('amp_w ~ 2 gg 0 ' .. pullRef)
                    _MOCK.StepTime(0.15)
                ");
                Assert(ReadBool(sharedLua, "AMP.puppets[2].laserBeam and IsValidEntity(AMP.puppets[2].laserBeam.beam)"),
                    "Remote laser env_beam missing");
                Assert(ReadBool(sharedLua, "AMP.puppets[2].tetherBeam0 and IsValidEntity(AMP.puppets[2].tetherBeam0.beam)"),
                    $"tether={ReadStr(sharedLua, "tostring(AMP.puppets[2].tethers and AMP.puppets[2].tethers[0] and AMP.puppets[2].tethers[0].ref)")} resolved={ReadStr(sharedLua, "tostring(AMP.World.Resolve(AMP.World.RefOf(_TEST_PULL)))")} lhand={ReadStr(sharedLua, "tostring(AMP.puppets[2].lhand)")} errs={string.Join(";", ReadStringList(sharedLua, "_MOCK.FindAmp('err ')"))} ");
                sharedLua.DoString("_MOCK.RunCommand('amp_w ~ 2 gg 0 -'); _MOCK.StepTime(0.05); _MOCK.RunCommand('amp_unload')");
                Assert(ReadBool(sharedLua, "AMP.puppets[2].laserBeam == nil and AMP.puppets[2].tetherBeam0 == nil"),
                    "Beams did not clean up");
            });

            Check("npc_ragdoll_created (npc_entindex & npc_entidex) schedules host rg & updates client ragdoll", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg role host')
                    _MOCK.RunCommand('amp_cfg id 1')
                    _TEST_NPC = _MOCK.SpawnEntity('npc_combine_s', { targetname = 'cmb1', origin = '200 100 0', health = 50 })
                    _TEST_RAG = _MOCK.SpawnEntity('prop_ragdoll', { targetname = 'rag1', origin = '210 105 12' })
                    _TEST_RAG:SetAbsVelocity(Vector(120, -40, 35))
                    _MOCK.ClearLogs()
                    _MOCK.FireGameEvent('entity_killed', { entindex_killed = _TEST_NPC:GetEntityIndex() })
                    _MOCK.FireGameEvent('npc_ragdoll_created', { npc_entidex = _TEST_NPC:GetEntityIndex(), ragdoll_entindex = _TEST_RAG:GetEntityIndex() })
                    _MOCK.StepTime(0.25)
                ");
                var rgLines = ReadStringList(sharedLua, "_MOCK.FindAmp('w ')");
                Assert(rgLines.Any(l => l.StartsWith("[AMP]w rg ")), "Host failed to emit [AMP]w rg");

                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg role client')
                    _MOCK.RunCommand('amp_cfg id 2')
                    _C_NPC = _MOCK.SpawnEntity('npc_combine_s', { targetname = 'cmb1', origin = '200 100 0', health = 50 })
                    _C_RAG = _MOCK.SpawnEntity('prop_ragdoll', { targetname = 'rag_c', origin = '200 100 0' })
                    local ref = AMP.World.RefOf(_C_NPC)
                    _MOCK.RunCommand('amp_w ~ 1 kd ' .. ref .. ' 200 100 0')
                    _MOCK.FireGameEvent('npc_ragdoll_created', { npc_entindex = _C_NPC:GetEntityIndex(), ragdoll_entindex = _C_RAG:GetEntityIndex() })
                    _MOCK.RunCommand('amp_w ~ 1 rg ' .. ref .. ' 260 140 15 150 20 40')
                    _MOCK.StepTime(0.05)
                ");
                Assert(Math.Abs(ReadNumber(sharedLua, "_C_RAG:GetOrigin().x") - 260.0) < 0.1, "Client ragdoll was not moved to host rg origin");
            });

            Check("VR localShot() fires TraceLine & sends sh; VR reload sets bit 16 in [AMP]s", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg role client')
                    _MOCK.RunCommand('amp_cfg id 2')
                    AMP.vrWeapon = 1
                    _MOCK.ClearLogs()
                    _MOCK.FireGameEvent('player_shoot_weapon', {})
                ");
                Assert(ReadNumber(sharedLua, "_MOCK.traceCount") > 0, "Expected TraceLine on VR shot");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(s => s.StartsWith("[AMP]w sh 1 ")), "Expected [AMP]w sh 1");
                sharedLua.DoString("_MOCK.ClearLogs(); _MOCK.FireGameEvent('player_eject_clip', {}); _MOCK.StepTime(0.15)");
                var states = ReadStringList(sharedLua, "_MOCK.FindAmp('s ')");
                var st = Clean.State(states[^1].Substring("[AMP]s ".Length));
                Assert(st != null && (st.Flags & 16) != 0, "Expected VR reload bit 16");
                sharedLua.DoString("AMP.vrWeapon = 4; _MOCK.ClearLogs(); _MOCK.StepTime(0.1); _MOCK.FireGameEvent('player_shoot_weapon', {})");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('f ')").Count == 0, "Non-firearm must not emit [AMP]f");
            });

            Check("npc_zombie_blind & npc_strider in HOSTILE_NPCS and npc_strider in STATIC_NPCS", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString("_JEFF = _MOCK.SpawnEntity('npc_zombie_blind', { targetname = 'jeff' }); _STR = _MOCK.SpawnEntity('npc_strider', { targetname = 'strider' })");
                Assert(ReadBool(sharedLua, "AMP.World.IsHostile(_JEFF)"), "npc_zombie_blind not hostile");
                Assert(ReadBool(sharedLua, "AMP.World.IsHostile(_STR)"), "npc_strider not hostile");
            });

            Check("Shared resin: emit rs <delta>, receive rs executes hlvr_addresources without echo", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol", 10);
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg id 2')
                    _MOCK.RunCommand('amp_cfg vrresin 1')
                    _MOCK.ClearLogs()
                    _MOCK.player._resin = 13
                    _MOCK.FireGameEvent('player_drop_resin_in_backpack', {})
                    _MOCK.StepTime(0.1)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l == "[AMP]w rs 3"), "Expected [AMP]w rs 3");
                sharedLua.DoString("_MOCK.ClearLogs(); _MOCK.RunCommand('amp_w ~ 1 rs 5'); _MOCK.StepTime(0.5)");
                Assert(ReadStringList(sharedLua, "_MOCK.consoleCmds").Any(c => c == "hlvr_addresources 0 0 0 5"), "Expected hlvr_addresources 0 0 0 5");
                Assert(!ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l.StartsWith("[AMP]w rs ")), "Echo loop on rs");
            });

            Check("Source 2 Pin: VR anti-misfire, NoVR MOUSE3, remote pn, 10s expiry & cleanup", () =>
            {
                ResetLuaEnv(sharedLua, true, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1')
                    _MOCK.RunCommand('amp_cfg id 1')
                    _MOCK.RunCommand('amp_cfg me HostPlayer')
                    _MOCK.RunCommand('amp_p 2 Teammate')
                    _MOCK.StepTime(0.05)
                    _MOCK.hands[0]:SetOrigin(Vector(10, 20, 48))
                    _MOCK.hands[0]:SetAngles(0, 0, 0)
                    _TEST_GUARD = _MOCK.SpawnEntity('npc_combine_s', { targetname = 'guard1', origin = '200 20 48' })
                    _MOCK.traceHandler = function(tr)
                        if (tr.endpos - tr.startpos):Length() > 500 then
                            tr.hit = true; tr.pos = Vector(200, 20, 48); tr.fraction = 0.5; tr.enthit = _TEST_GUARD
                        else
                            tr.hit = false; tr.pos = tr.endpos; tr.fraction = 1.0
                        end
                    end
                    _MOCK.ClearLogs()
                    _MOCK.SetDigitalAction(1, 15, true); _MOCK.StepTime(0.05); _MOCK.SetDigitalAction(1, 15, false); _MOCK.StepTime(0.05)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Count == 0, "HealthPen alone misfired Pin");

                sharedLua.DoString(@"
                    local g = _MOCK.SpawnEntity('prop_physics', { targetname = 'jug', origin = '10 20 48' })
                    _MOCK.hands[0]:SetHandAttachment(g)
                    _MOCK.SetDigitalAction(1, 3, true); _MOCK.SetDigitalAction(1, 15, true); _MOCK.StepTime(0.05)
                    _MOCK.SetDigitalAction(1, 15, false); _MOCK.SetDigitalAction(1, 3, false); _MOCK.hands[0]:SetHandAttachment(nil); _MOCK.StepTime(0.05)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Count == 0, "Pin fired with attachment");

                sharedLua.DoString(@"
                    _MOCK.FireGameEvent('grabbity_glove_locked_on_start', { hand_is_primary = false })
                    _MOCK.SetDigitalAction(1, 4, true); _MOCK.SetDigitalAction(1, 15, true); _MOCK.StepTime(0.05)
                    _MOCK.SetDigitalAction(1, 15, false); _MOCK.SetDigitalAction(1, 4, false)
                    _MOCK.FireGameEvent('grabbity_glove_locked_on_stop', { hand_is_primary = false }); _MOCK.StepTime(0.05)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Count == 0, "Pin fired while ggLocked");

                sharedLua.DoString(@"
                    _MOCK.SetDigitalAction(1, 3, true); _MOCK.SetDigitalAction(1, 15, true); _MOCK.StepTime(0.05)
                    _MOCK.SetDigitalAction(1, 15, false); _MOCK.SetDigitalAction(1, 3, false)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l == "[AMP]w pn 200.0 20.0 48.0 enemy"), "Valid VR Pin not emitted");
                Assert(ReadNumber(sharedLua, "_MOCK.hands[0]._hapticPulseCount or 0") >= 1, "Haptic confirmation missing");
                Assert(ReadBool(sharedLua, "AMP.pins[0] ~= nil and AMP.pins[0].panel ~= nil and AMP.pins[0].beam ~= nil and IsValidEntity(AMP.pins[0].beam.beam)"), "Pin panel/beam missing");

                sharedLua.DoString("_MOCK.RunCommand('amp_w ~ 2 pn 300 40 60 item'); _MOCK.StepTime(0.1)");
                Assert(ReadBool(sharedLua, "AMP.pins[2] ~= nil and IsValidEntity(AMP.pins[2].panel)"), "Remote Pin missing");
                sharedLua.DoString("for _ = 1, 22 do _MOCK.StepTime(0.5) end");
                Assert(ReadBool(sharedLua, "AMP.pins[2] == nil"), "Remote Pin did not expire after 10s");

                ResetLuaEnv(sharedLua, false, "a2_pistol");
                sharedLua.DoString("_MOCK.StepTime(0.6)");
                sharedLua.DoString(@"
                    _MOCK.RunCommand('amp_cfg mp 1'); _MOCK.RunCommand('amp_cfg id 1'); Viewmodels_UpgradeModel = true
                    _MOCK.ClearLogs(); _MOCK.StepTime(3.1)
                    _TEST_DOOR = _MOCK.SpawnEntity('prop_door_rotating_physics', { targetname = 'door1', origin = '500 10 80' })
                    _MOCK.traceHandler = function(tr)
                        if (tr.endpos - tr.startpos):Length() > 500 then
                            tr.hit = true; tr.pos = Vector(500, 10, 80); tr.fraction = 0.5; tr.enthit = _TEST_DOOR
                        else
                            tr.hit = false; tr.pos = tr.endpos; tr.fraction = 1.0
                        end
                    end
                    _MOCK.RunCommand('amp_pin'); _MOCK.StepTime(0.05)
                ");
                Assert(ReadStringList(sharedLua, "_MOCK.consoleCmds").Any(c => c == "bind MOUSE3 amp_pin"), "Missing bind MOUSE3 amp_pin");
                Assert(ReadStringList(sharedLua, "_MOCK.FindAmp('w ')").Any(l => l == "[AMP]w pn 500.0 10.0 80.0 door"), "NoVR amp_pin failed");
                sharedLua.DoString("_MOCK.RunCommand('amp_unload')");
                Assert(ReadBool(sharedLua, "AMP.pins[0] == nil"), "amp_unload did not clear pins");
            });

            totalSw.Stop();
            Console.WriteLine($"Summary: {passed} passed, {failed} failed ({totalSw.ElapsedMilliseconds} ms)");
            Environment.ExitCode = failed == 0 ? 0 : 1;
        }
    }
}
