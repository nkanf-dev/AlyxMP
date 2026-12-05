using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;

namespace AlyxMP
{
    /// <summary>Remembered launcher choices, stored as key=value lines in %APPDATA%\AlyxMP\settings.txt.</summary>
    sealed class Settings
    {
        static readonly string FilePath = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "AlyxMP", "settings.txt");

        public string Name = Environment.UserName;
        public string JoinAddress = "";
        public List<string> RecentJoins = new List<string>();
        public int Port = Session.DefaultPort;
        public bool Upnp = true;
        public bool NoVR = true;
        public bool Windowed = true;
        public int VConPort = 29000;
        public string ExtraArgs = "";
        public string GameDir = "";
        public bool AutoUpdate;             // install new versions by themselves (Updater)

        // in-game settings menu (ESC)
        public bool AutoReload = true;      // NoVR: guns reload by themselves when the magazine runs dry
        public bool NameTags = true;
        public bool InteractDot = true;
        public bool TurnCarried = true;     // NoVR: hold the right mouse button to turn what you carry
        public bool PlayerList = true;
        public bool ChatFeed = true;
        public bool ZoneOutlines = true;
        public bool VrBody = true;
        public int VrBodyOpacity = 100;
        public bool ShareResin = true;
        public bool VrPanel = true;
        public bool CoopRevive = true;
        public bool ShareAmmo = true;

        // Positional Opus voice chat (v1.1.0, opt-in)
        public bool VoiceEnabled = false;
        public bool VoiceMuted = false;
        public bool VoicePositional = true;
        public bool VoiceRadio = false;
        public bool VoicePtt = false;
        public int VoicePttKey = 0x56;          // 'V'
        public int VoiceVad = 15;               // 2..250 -> 0.002..0.250
        public int VoiceVolume = 100;           // 0..200 (%)
        public int VoiceMicGain = 100;          // 20..400 (%)
        public int VoiceBitrate = 28000;        // 12000..64000 bps
        public int VoiceInputDevice = -1;
        public int VoiceOutputDevice = -1;
        public string VoiceInputName = "";
        public string VoiceOutputName = "";

        public int VrBodyAlpha => (int)Math.Round(Math.Max(0, Math.Min(100, VrBodyOpacity)) * 255.0 / 100.0);

        public VoiceConfig ToVoiceConfig() => new VoiceConfig
        {
            Enabled = VoiceEnabled,
            Muted = VoiceMuted,
            Positional = VoicePositional,
            RadioMode = VoiceRadio,
            PushToTalk = VoicePtt,
            PttVirtualKey = VoicePttKey,
            VadThreshold = Math.Max(0.002f, Math.Min(0.25f, VoiceVad / 1000f)),
            OutputVolume = Math.Max(0f, Math.Min(2f, VoiceVolume / 100f)),
            MicGain = Math.Max(0.2f, Math.Min(4f, VoiceMicGain / 100f)),
            Bitrate = Math.Max(12000, Math.Min(64000, VoiceBitrate)),
            InputDeviceIndex = VoiceEngine.ResolveDeviceIndex(VoiceEngine.GetInputDevices(), VoiceInputDevice, VoiceInputName),
            OutputDeviceIndex = VoiceEngine.ResolveDeviceIndex(VoiceEngine.GetOutputDevices(), VoiceOutputDevice, VoiceOutputName),
        };

        public static Settings Load()
        {
            var s = new Settings();
            try
            {
                if (!File.Exists(FilePath)) return s;
                var d = new Dictionary<string, string>();
                foreach (var line in File.ReadAllLines(FilePath))
                {
                    int eq = line.IndexOf('=');
                    if (eq > 0) d[line.Substring(0, eq).Trim()] = line.Substring(eq + 1).Trim();
                }
                string v;
                if (d.TryGetValue("name", out v) && v.Length > 0) s.Name = v;
                if (d.TryGetValue("join", out v)) s.JoinAddress = v;
                if (d.TryGetValue("recentjoins", out v) && v.Length > 0)
                {
                    foreach (var item in v.Split('|'))
                    {
                        var trimmed = item.Trim();
                        if (trimmed.Length > 0 && !s.RecentJoins.Contains(trimmed))
                            s.RecentJoins.Add(trimmed);
                    }
                }
                if (d.TryGetValue("port", out v) && int.TryParse(v, out var port)) s.Port = port;
                if (d.TryGetValue("upnp", out v)) s.Upnp = v == "1";
                if (d.TryGetValue("novr", out v)) s.NoVR = v == "1";
                if (d.TryGetValue("windowed", out v)) s.Windowed = v == "1";
                if (d.TryGetValue("vconport", out v) && int.TryParse(v, out var vp)) s.VConPort = vp;
                if (d.TryGetValue("extra", out v)) s.ExtraArgs = v;
                if (d.TryGetValue("gamedir", out v)) s.GameDir = v;
                if (d.TryGetValue("autoupdate", out v)) s.AutoUpdate = v == "1";
                if (d.TryGetValue("autoreload", out v)) s.AutoReload = v == "1";
                if (d.TryGetValue("nametags", out v)) s.NameTags = v == "1";
                if (d.TryGetValue("interactdot", out v)) s.InteractDot = v == "1";
                if (d.TryGetValue("turncarried", out v)) s.TurnCarried = v == "1";
                if (d.TryGetValue("playerlist", out v)) s.PlayerList = v == "1";
                if (d.TryGetValue("chatfeed", out v)) s.ChatFeed = v == "1";
                if (d.TryGetValue("zoneoutlines", out v)) s.ZoneOutlines = v == "1";
                if (d.TryGetValue("vrbody", out v)) s.VrBody = v == "1";
                if (d.TryGetValue("vrbodyopacity", out v) && int.TryParse(v, out var op)) s.VrBodyOpacity = Math.Max(0, Math.Min(100, op));
                if (d.TryGetValue("vrresin", out v)) s.ShareResin = v == "1";
                if (d.TryGetValue("vrpanel", out v)) s.VrPanel = v == "1";
                if (d.TryGetValue("cooprevive", out v)) s.CoopRevive = v == "1";
                if (d.TryGetValue("shareammo", out v)) s.ShareAmmo = v == "1";
                if (d.TryGetValue("voiceenabled", out v)) s.VoiceEnabled = v == "1";
                if (d.TryGetValue("voicemuted", out v)) s.VoiceMuted = v == "1";
                if (d.TryGetValue("voicepositional", out v)) s.VoicePositional = v == "1";
                if (d.TryGetValue("voiceradio", out v)) s.VoiceRadio = v == "1";
                if (d.TryGetValue("voiceptt", out v)) s.VoicePtt = v == "1";
                if (d.TryGetValue("voicepttkey", out v) && int.TryParse(v, out var pk)) s.VoicePttKey = pk;
                if (d.TryGetValue("voicevad", out v) && int.TryParse(v, out var vv)) s.VoiceVad = Math.Max(2, Math.Min(250, vv));
                if (d.TryGetValue("voicevolume", out v) && int.TryParse(v, out var vol)) s.VoiceVolume = Math.Max(0, Math.Min(200, vol));
                if (d.TryGetValue("voicemicgain", out v) && int.TryParse(v, out var mg)) s.VoiceMicGain = Math.Max(20, Math.Min(400, mg));
                if (d.TryGetValue("voicebitrate", out v) && int.TryParse(v, out var br)) s.VoiceBitrate = Math.Max(12000, Math.Min(64000, br));
                if (d.TryGetValue("voicein", out v) && int.TryParse(v, out var vi)) s.VoiceInputDevice = vi;
                if (d.TryGetValue("voiceout", out v) && int.TryParse(v, out var vo)) s.VoiceOutputDevice = vo;
                if (d.TryGetValue("voiceinname", out v)) s.VoiceInputName = v;
                if (d.TryGetValue("voiceoutname", out v)) s.VoiceOutputName = v;
            }
            catch (Exception) { }
            return s;
        }

        /// <summary>The in-game switches, as the mod's amp_cfg keys.</summary>
        public IEnumerable<KeyValuePair<string, string>> GameConfig()
        {
            yield return new KeyValuePair<string, string>("tags", NameTags ? "1" : "0");
            yield return new KeyValuePair<string, string>("dot", InteractDot ? "1" : "0");
            yield return new KeyValuePair<string, string>("turn", TurnCarried ? "1" : "0");
            yield return new KeyValuePair<string, string>("list", PlayerList ? "1" : "0");
            yield return new KeyValuePair<string, string>("feed", ChatFeed ? "1" : "0");
            yield return new KeyValuePair<string, string>("zones", ZoneOutlines ? "1" : "0");
            yield return new KeyValuePair<string, string>("autoreload", AutoReload ? "1" : "0");
            yield return new KeyValuePair<string, string>("vrbody", VrBody ? "1" : "0");
            yield return new KeyValuePair<string, string>("vralpha", VrBodyAlpha.ToString(CultureInfo.InvariantCulture));
            yield return new KeyValuePair<string, string>("vrresin", ShareResin ? "1" : "0");
            yield return new KeyValuePair<string, string>("vrpanel", VrPanel ? "1" : "0");
            yield return new KeyValuePair<string, string>("cooprevive", CoopRevive ? "1" : "0");
            yield return new KeyValuePair<string, string>("shareammo", ShareAmmo ? "1" : "0");
            yield return new KeyValuePair<string, string>("vrmute", VoiceMuted ? "1" : "0");
        }

        /// <summary>A switch flipped in the in-game settings menu (an amp_cfg key, as GameConfig sends them).</summary>
        public bool SetFromGame(string key, string value)
        {
            bool on = value == "1";
            switch (key)
            {
                case "tags": NameTags = on; break;
                case "dot": InteractDot = on; break;
                case "turn": TurnCarried = on; break;
                case "list": PlayerList = on; break;
                case "feed": ChatFeed = on; break;
                case "zones": ZoneOutlines = on; break;
                case "autoreload": AutoReload = on; break;
                case "vrbody": VrBody = on; break;
                case "vralpha": if (int.TryParse(value, out var a)) VrBodyOpacity = (int)Math.Round(Math.Max(0, Math.Min(255, a)) * 100.0 / 255.0); break;
                case "vrresin": ShareResin = on; break;
                case "vrpanel": VrPanel = on; break;
                case "cooprevive": CoopRevive = on; break;
                case "shareammo": ShareAmmo = on; break;
                case "vrmute": VoiceMuted = on; break;
                default: return false;
            }
            Save();
            return true;
        }

        public void RecordRecentJoin(string addr)
        {
            addr = (addr ?? "").Trim();
            if (addr.Length == 0 || addr.Contains("|")) return;
            RecentJoins.RemoveAll(x => string.Equals(x, addr, StringComparison.OrdinalIgnoreCase));
            RecentJoins.Insert(0, addr);
            if (RecentJoins.Count > 6) RecentJoins.RemoveRange(6, RecentJoins.Count - 6);
            JoinAddress = addr;
            Save();
        }

        public void Save()
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(FilePath));
                File.WriteAllLines(FilePath, new[]
                {
                    "name=" + Name,
                    "join=" + JoinAddress,
                    "recentjoins=" + string.Join("|", RecentJoins),
                    "port=" + Port,
                    "upnp=" + (Upnp ? "1" : "0"),
                    "novr=" + (NoVR ? "1" : "0"),
                    "windowed=" + (Windowed ? "1" : "0"),
                    "vconport=" + VConPort,
                    "extra=" + ExtraArgs,
                    "gamedir=" + GameDir,
                    "autoupdate=" + (AutoUpdate ? "1" : "0"),
                    "autoreload=" + (AutoReload ? "1" : "0"),
                    "nametags=" + (NameTags ? "1" : "0"),
                    "interactdot=" + (InteractDot ? "1" : "0"),
                    "turncarried=" + (TurnCarried ? "1" : "0"),
                    "playerlist=" + (PlayerList ? "1" : "0"),
                    "chatfeed=" + (ChatFeed ? "1" : "0"),
                    "zoneoutlines=" + (ZoneOutlines ? "1" : "0"),
                    "vrbody=" + (VrBody ? "1" : "0"),
                    "vrbodyopacity=" + Math.Max(0, Math.Min(100, VrBodyOpacity)),
                    "vrresin=" + (ShareResin ? "1" : "0"),
                    "vrpanel=" + (VrPanel ? "1" : "0"),
                    "cooprevive=" + (CoopRevive ? "1" : "0"),
                    "shareammo=" + (ShareAmmo ? "1" : "0"),
                    "voiceenabled=" + (VoiceEnabled ? "1" : "0"),
                    "voicemuted=" + (VoiceMuted ? "1" : "0"),
                    "voicepositional=" + (VoicePositional ? "1" : "0"),
                    "voiceradio=" + (VoiceRadio ? "1" : "0"),
                    "voiceptt=" + (VoicePtt ? "1" : "0"),
                    "voicepttkey=" + VoicePttKey,
                    "voicevad=" + VoiceVad,
                    "voicevolume=" + VoiceVolume,
                    "voicemicgain=" + VoiceMicGain,
                    "voicebitrate=" + VoiceBitrate,
                    "voicein=" + VoiceInputDevice,
                    "voiceout=" + VoiceOutputDevice,
                    "voiceinname=" + (VoiceInputName ?? ""),
                    "voiceoutname=" + (VoiceOutputName ?? ""),
                });
            }
            catch (Exception) { }
        }
    }
}
