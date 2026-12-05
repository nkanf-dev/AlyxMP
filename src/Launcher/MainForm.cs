using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Net;
using System.Threading.Tasks;
using System.Windows.Forms;

namespace AlyxMP
{
    sealed class MainForm : Form
    {
        readonly string hla;
        readonly Settings settings;
        readonly GameLink game;
        readonly Session session;

        readonly TextBox nameBox = Theme.TextBox();
        readonly TextBox portBox = Theme.TextBox();
        readonly TextBox hostPwBox = Theme.TextBox();
        readonly CheckBox upnpCheck = Theme.Check("Open the port on my router automatically (UPnP)");
        readonly Button hostButton = Theme.Button("START HOSTING", true);
        readonly Label shareLabel = Theme.Label("", Theme.UiBold, Theme.Accent);
        readonly Button copyButton = Theme.Button("Copy");
        readonly LinkLabel publicIpLink = new LinkLabel { Text = "show my public IP", AutoSize = true };
        readonly ComboBox joinBox = new ComboBox { DropDownStyle = ComboBoxStyle.DropDown, BackColor = Theme.Field, ForeColor = Theme.Text, FlatStyle = FlatStyle.Flat, Font = Theme.Ui };
        readonly TextBox joinPwBox = Theme.TextBox();
        readonly Button joinButton = Theme.Button("JOIN", true);
        readonly CheckBox novrCheck = Theme.Check("Play without a VR headset (NoVR: mouse && keyboard)");
        readonly CheckBox windowedCheck = Theme.Check("Windowed");
        readonly CheckBox nameTagsCheck = Theme.Check("Show name tags");
        readonly CheckBox playerListCheck = Theme.Check("Show player list");
        readonly CheckBox chatFeedCheck = Theme.Check("Show chat feed");
        readonly CheckBox zoneOutlinesCheck = Theme.Check("Show zone outlines");
        readonly CheckBox vrBodyCheck = Theme.Check("VR: show body + gloves");
        readonly NumericUpDown vrOpacityInput = new NumericUpDown { Minimum = 0, Maximum = 100, Increment = 5, Value = 100, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, Font = Theme.Ui };
        readonly CheckBox shareResinCheck = Theme.Check("Share resin");
        readonly CheckBox vrPanelCheck = Theme.Check("In-VR menu panel");
        readonly CheckBox coopReviveCheck = Theme.Check("Co-op revive");
        readonly CheckBox shareAmmoCheck = Theme.Check("VR ammo tossing");
        readonly CheckBox voiceEnableCheck = Theme.Check("Positional voice");
        readonly CheckBox voiceMuteCheck = Theme.Check("Mute");
        readonly CheckBox voicePosCheck = Theme.Check("3D spatial");
        readonly CheckBox voicePttCheck = Theme.Check("PTT (V)");
        readonly Button voiceTestBtn = Theme.Button("Test");
        readonly Button voiceCfgBtn = Theme.Button("Cfg");
        readonly NumericUpDown voiceVolInput = new NumericUpDown { Minimum = 0, Maximum = 200, Increment = 10, Value = 100, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, Font = Theme.Ui };
        readonly ComboBox voiceMicCombo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, BackColor = Theme.Field, ForeColor = Theme.Text, FlatStyle = FlatStyle.Flat, Font = Theme.Ui };
        readonly Button consoleButton = Theme.Button("CONSOLE");
        readonly Button launchButton = Theme.Button("LAUNCH HALF-LIFE: ALYX", true);
        readonly Button resyncButton = Theme.Button("RESYNC MY WORLD");
        readonly Button leaveButton = Theme.Button("LEAVE SESSION");
        readonly ListView playerList = new ListView();
        readonly RichTextBox chatBox = Theme.LogBox();
        readonly TextBox chatInput = Theme.TextBox();
        readonly Button chatSend = Theme.Button("Send");
        readonly RichTextBox logBox = Theme.LogBox();
        readonly Label gameStatus = Theme.Label("", Theme.UiBold);
        readonly Label modStatus = Theme.Label("", Theme.UiBold);
        readonly Label sessionStatus = Theme.Label("", Theme.UiBold);
        readonly Timer refresh = new Timer { Interval = 500 };
        readonly Panel updateBanner = new Panel { Visible = false };
        readonly Label updateLabel = Theme.Label("", Theme.UiBold, Theme.Accent);
        readonly Button updateButton = Theme.Button("UPDATE", true);
        readonly LinkLabel updatesLink = new LinkLabel { Text = "update log", AutoSize = true };
        Label versionLabel;

        readonly StartupAction startup;
        readonly ChatOverlay chatOverlay;
        readonly MenuKeys menuKeys;
        readonly VoiceEngine voice = new VoiceEngine();
        readonly MpConsoleForm consoleForm = new MpConsoleForm();
        readonly ConcurrentDictionary<int, bool> speakingMap = new ConcurrentDictionary<int, bool>();
        int mappedPort;
        string shareAddress;
        string joinCode;
        bool suppressAutoLaunch;
        bool loadingSettings;

        // updates (Updater)
        List<Release> releases = new List<Release>();
        Release newer;
        string updateError;
        bool checking, updating;
        Version autoTried;
        DateTime nextUpdateCheck;

        public MainForm(string hla, Settings settings, GameLink game, StartupAction startup)
        {
            this.startup = startup ?? new StartupAction();
            this.hla = hla;
            this.settings = settings;
            this.game = game;
            session = new Session(game, hla) { Prefs = settings };
            HlaUi.Init(hla);

            Text = "Alyx Multiplayer";
            Theme.Apply(this);
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;
            StartPosition = FormStartPosition.CenterScreen;
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { }

            PopulateVoiceDevices();
            BuildLayout();
            Theme.ScaleLayout(this, new Size(900, 776));
            updatesLink.Location = new Point(versionLabel.Right + Theme.Px(6), versionLabel.Top);
            foreach (ColumnHeader col in playerList.Columns) col.Width = Theme.Px(col.Width);
            LoadSettings();

            session.AttachVoice(voice);
            voice.ApplyConfig(settings.ToVoiceConfig());
            voice.Log = msg => Ui(() => AddLog(msg, Theme.Text));
            voice.LevelChanged = lvl => consoleForm.SetMicLevel(lvl);
            voice.SpeakingChanged = (id, spk) =>
            {
                int sid = id == 0 ? session.MyId : id;
                if (sid > 0) speakingMap[sid] = spk;
                if (session.Active) session.NotifySpeaking(sid, spk);
            };
            voice.StatusChanged = () => Ui(RefreshState);

            game.Log += msg => Ui(() => AddLog(msg, Theme.Muted));
            session.Log += msg => Ui(() => AddLog(msg, Theme.Text));
            session.Chat += (name, text) => Ui(() =>
            {
                Theme.AppendLine(chatBox, $"{name}: {text}", Theme.Text);
                consoleForm.AppendLog($"[CHAT] {name}: {text}", ConsoleCategory.Game);
            });
            session.Changed += () => Ui(RefreshState);

            consoleForm.ActionRequested += act => Ui(() =>
            {
                switch (act)
                {
                    case "resync": session.Resync(); break;
                    case "save": session.SaveGame(); break;
                    case "checkpoint": session.SendChat("/checkpoint"); break;
                    case "unstuck": game.Send("amp_unstuck"); break;
                    case "rally": game.Send("amp_rally"); break;
                    case "voicemute": ToggleVoiceMute(); break;
                }
            });
            consoleForm.SlashCommandSubmitted += cmd => session.SendChat(cmd);
            consoleForm.RawConsoleCommandSubmitted += cmd => game.Send(cmd);
            consoleForm.ExtraDiagnosticsProvider = () =>
                $"Voice UDP tx/rx={voice.PacketsSentUdp}/{voice.PacketsReceivedUdp}, " +
                $"TCP tx/rx={voice.PacketsSentTcp}/{voice.PacketsReceivedTcp}, " +
                $"Lost/FEC={voice.PacketsLost}, In='{voice.ActiveInputName}', Out='{voice.ActiveOutputName}'";

            refresh.Tick += (s, e) => RefreshState();
            refresh.Start();
            chatOverlay = new ChatOverlay(text => session.SendChat(text), () => session.Active);
            // the in-game settings menu: ESC opens it (NoVR, in a level), the switches flipped in it are kept here
            menuKeys = new MenuKeys(() => game.InLevel && !game.IsVR, () => game.Send("amp_menu"));
            game.Menu += open => Ui(() => menuKeys.SetOpen(open));
            game.Setting += (key, value) => Ui(() =>
            {
                if (settings.SetFromGame(key, value))
                {
                    SyncOptionChecks();
                    if (key == "vrmute") voice.SetMuted(settings.VoiceMuted);
                    if (key == "autoreload") OnSettingChanged(key);
                }
            });
            // the in-game menu's buttons: the same as the ones here
            game.MenuAction += act => Ui(() =>
            {
                switch (act)
                {
                    case "save": session.SaveGame(); break;
                    case "syncall":
                    case "resync": session.Resync(); break;
                    case "unstuck": game.Send("amp_unstuck"); break;
                    case "tphost": session.SendChat("/tp host"); break;
                    case "rally": game.Send("amp_rally"); break;
                    case "gather": session.SendChat("/gather"); break;
                    case "toss_pistol": game.Send("amp_toss pistol"); break;
                    case "toss_shotgun": game.Send("amp_toss shotgun"); break;
                    case "toss_smg": game.Send("amp_toss smg"); break;
                    case "toss_health": game.Send("amp_toss health"); break;
                    case "toss_grenade": game.Send("amp_toss grenade"); break;
                    case "voicemute": ToggleVoiceMute(); break;
                    case "stophost":
                    case "leave": if (session.Active) LeaveSession(); break;
                }
            });

            AddLog($"Alyx MP {ModFiles.Label} - Half-Life: Alyx at {hla}", Theme.Muted);
            if (!ModFiles.ModInstalled(hla))
                AddLog("The mod's game files are missing. Run AlyxMP-Setup.exe again.", Theme.Bad);
            if (!ModFiles.NoVRInstalled(hla))
            {
                novrCheck.Checked = false;
                novrCheck.Enabled = false;
                novrCheck.Text = "Play without a VR headset (NoVR isn't installed)";
            }
            RefreshState();
            Shown += (s, e) =>
            {
                RunStartupAction();
                CheckForUpdates(null);
            };
        }

        /// <summary>A switch that changes game files was flipped in the in-game settings menu.</summary>
        void OnSettingChanged(string what)
        {
            session.ApplyPrefs();
            try
            {
                // these change game files, which the game reads when it starts
                if (ModFiles.NoVRInstalled(hla))
                {
                    ModFiles.SetAutoReload(hla, settings.AutoReload);
                    ModFiles.EnsureHud(hla);
                }
            }
            catch (Exception e)
            {
                AddLog("Couldn't change the game files: " + e.Message, Theme.Bad);
            }
        }

        void RunStartupAction()
        {
            var a = startup;
            if (!string.IsNullOrWhiteSpace(a.Name)) nameBox.Text = a.Name;
            if (a.NoUpnp) upnpCheck.Checked = false;
            suppressAutoLaunch = a.NoLaunch;
            if (a.HostPort > 0)
            {
                portBox.Text = a.HostPort.ToString();
                if (a.Password != null) hostPwBox.Text = a.Password;
                ToggleHost();
            }
            else if (!string.IsNullOrWhiteSpace(a.Join))
            {
                joinBox.Text = a.Join;
                if (a.Password != null) joinPwBox.Text = a.Password;
                DoJoin();
            }
        }

        // ------------------------------------------------------------------ layout

        void BuildLayout()
        {
            var title = Theme.Label("ALYX MULTIPLAYER", Theme.Title, Theme.Accent);
            title.Location = new Point(18, 10);
            versionLabel = Theme.Label("v" + ModFiles.Label, Theme.Ui, Theme.Muted);
            versionLabel.Location = new Point(400, 32);
            StyleLink(updatesLink);
            updatesLink.LinkClicked += (s, e) => ShowUpdates();
            Controls.Add(updatesLink);

            // shown when a newer version is out
            updateBanner.SetBounds(560, 8, 320, 44);
            updateBanner.BackColor = Color.FromArgb(62, 46, 16);
            updateBanner.Paint += (s, e) =>
            {
                using (var pen = new Pen(Theme.AccentDim))
                    e.Graphics.DrawRectangle(pen, 0, 0, updateBanner.Width - 1, updateBanner.Height - 1);
            };
            updateLabel.Location = new Point(10, 6);
            var whatsNew = new LinkLabel { Text = "what's new", AutoSize = true, Location = new Point(10, 24) };
            StyleLink(whatsNew);
            whatsNew.LinkClicked += (s, e) => ShowUpdates();
            updateButton.SetBounds(216, 7, 94, 30);
            updateButton.Click += (s, e) => StartUpdate(false);
            updateBanner.Controls.AddRange(new Control[] { updateLabel, whatsNew, updateButton });
            Controls.Add(updateBanner);
            gameStatus.Location = new Point(22, 58);
            modStatus.Location = new Point(300, 58);
            sessionStatus.Location = new Point(520, 58);
            Controls.AddRange(new Control[] { title, versionLabel, gameStatus, modStatus, sessionStatus });

            var nameLabel = Theme.Label("YOUR NAME", Theme.Header, Theme.Accent);
            nameLabel.Location = new Point(20, 90);
            nameBox.SetBounds(110, 87, 210, 22);
            nameBox.MaxLength = 20;
            consoleButton.SetBounds(330, 84, 100, 27);
            consoleButton.Click += (s, e) => OpenConsole();
            Controls.AddRange(new Control[] { nameLabel, nameBox, consoleButton });

            // host
            var host = Theme.Section("Host a game", new Rectangle(20, 118, 410, 174));
            var portLabel = Theme.Label("Port");
            portLabel.Location = new Point(14, 32);
            portBox.SetBounds(50, 29, 64, 22);
            var pwLabel = Theme.Label("Password (optional)");
            pwLabel.Location = new Point(130, 32);
            hostPwBox.SetBounds(250, 29, 146, 22);
            upnpCheck.Location = new Point(14, 58);
            hostButton.SetBounds(14, 83, 382, 32);
            hostButton.Click += (s, e) => ToggleHost();
            shareLabel.Location = new Point(14, 123);
            copyButton.SetBounds(330, 142, 66, 24);
            copyButton.Visible = false;
            copyButton.Click += (s, e) => { if (shareAddress != null) Clipboard.SetText(shareAddress); };
            publicIpLink.Location = new Point(14, 146);
            StyleLink(publicIpLink);
            publicIpLink.Visible = false;
            publicIpLink.LinkClicked += (s, e) => ShowPublicIp();
            host.Controls.AddRange(new Control[] { portLabel, portBox, pwLabel, hostPwBox, upnpCheck, hostButton, shareLabel, copyButton, publicIpLink });
            Controls.Add(host);

            // join
            var join = Theme.Section("Join a game", new Rectangle(20, 298, 410, 96));
            var addrLabel = Theme.Label("Address");
            addrLabel.Location = new Point(14, 30);
            joinBox.SetBounds(80, 27, 316, 22);
            var jpwLabel = Theme.Label("Password");
            jpwLabel.Location = new Point(14, 60);
            joinPwBox.SetBounds(80, 57, 150, 22);
            joinButton.SetBounds(246, 54, 150, 30);
            joinButton.Click += (s, e) => DoJoin();
            joinBox.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; DoJoin(); } };
            join.Controls.AddRange(new Control[] { addrLabel, joinBox, jpwLabel, joinPwBox, joinButton });
            Controls.Add(join);

            // game + voice
            var gameBox = Theme.Section("Game & Co-op", new Rectangle(20, 400, 410, 360));
            novrCheck.Location = new Point(14, 28);
            windowedCheck.Location = new Point(14, 50);
            launchButton.SetBounds(14, 74, 382, 34);
            launchButton.Click += (s, e) => LaunchGame();
            resyncButton.SetBounds(14, 114, 186, 28);
            resyncButton.Click += (s, e) => session.Resync();
            leaveButton.SetBounds(210, 114, 186, 28);
            leaveButton.Click += (s, e) => LeaveSession();
            nameTagsCheck.Location = new Point(14, 150);
            playerListCheck.Location = new Point(220, 150);
            chatFeedCheck.Location = new Point(14, 173);
            zoneOutlinesCheck.Location = new Point(220, 173);
            vrBodyCheck.Location = new Point(14, 196);
            shareResinCheck.Location = new Point(220, 196);
            vrPanelCheck.Location = new Point(14, 219);
            coopReviveCheck.Location = new Point(220, 219);
            var vrOpacityLabel = Theme.Label("Body %");
            vrOpacityLabel.Location = new Point(14, 245);
            vrOpacityInput.SetBounds(72, 242, 56, 22);
            shareAmmoCheck.Location = new Point(220, 242);

            voiceEnableCheck.Location = new Point(14, 274);
            voiceMuteCheck.Location = new Point(148, 274);
            voicePosCheck.Location = new Point(218, 274);
            voiceTestBtn.SetBounds(328, 272, 68, 23);
            voiceTestBtn.Click += (s, e) =>
            {
                voice.LoopbackTest = !voice.LoopbackTest;
                voiceTestBtn.Text = voice.LoopbackTest ? "Stop" : "Test";
                if (voice.LoopbackTest) AddLog("Voice loopback active - speak to test your mic.", Theme.Muted);
            };
            voicePttCheck.Location = new Point(14, 300);
            var voiceVolLabel = Theme.Label("Vol");
            voiceVolLabel.Location = new Point(114, 303);
            voiceVolInput.SetBounds(140, 300, 52, 22);
            var voiceMicLabel = Theme.Label("Mic");
            voiceMicLabel.Location = new Point(198, 303);
            voiceMicCombo.SetBounds(224, 299, 126, 23);
            voiceCfgBtn.SetBounds(354, 299, 42, 23);
            voiceCfgBtn.Click += (s, e) => OpenVoiceSettings();
            var voiceHint = Theme.Label("48 kHz Opus voice (UDP + TCP fallback); off = zero overhead.", Theme.Ui, Theme.Muted);
            voiceHint.Location = new Point(14, 330);

            vrOpacityInput.ValueChanged += (s, e) => { if (!loadingSettings) { SaveSettings(); session.ApplyPrefs(); } };
            foreach (var cb in new[] { nameTagsCheck, playerListCheck, chatFeedCheck, zoneOutlinesCheck, vrBodyCheck, shareResinCheck, vrPanelCheck, coopReviveCheck, shareAmmoCheck })
                cb.CheckedChanged += (s, e) => { if (!loadingSettings) { vrOpacityInput.Enabled = vrBodyCheck.Checked; SaveSettings(); session.ApplyPrefs(); } };
            foreach (var cb in new[] { voiceEnableCheck, voiceMuteCheck, voicePosCheck, voicePttCheck })
                cb.CheckedChanged += (s, e) => { if (!loadingSettings) ApplyVoiceUi(); };
            voiceVolInput.ValueChanged += (s, e) => { if (!loadingSettings) ApplyVoiceUi(); };
            voiceMicCombo.SelectedIndexChanged += (s, e) => { if (!loadingSettings) ApplyVoiceUi(); };

            gameBox.Controls.AddRange(new Control[]
            {
                novrCheck, windowedCheck, launchButton, resyncButton, leaveButton,
                nameTagsCheck, playerListCheck, chatFeedCheck, zoneOutlinesCheck, vrBodyCheck, shareResinCheck,
                vrPanelCheck, coopReviveCheck, vrOpacityLabel, vrOpacityInput, shareAmmoCheck,
                voiceEnableCheck, voiceMuteCheck, voicePosCheck, voiceTestBtn, voicePttCheck, voiceVolLabel, voiceVolInput,
                voiceMicLabel, voiceMicCombo, voiceCfgBtn, voiceHint,
            });
            Controls.Add(gameBox);

            // players
            var playersBox = Theme.Section("Players", new Rectangle(450, 90, 430, 170));
            playerList.SetBounds(10, 26, 410, 134);
            playerList.View = View.Details;
            playerList.FullRowSelect = true;
            playerList.HeaderStyle = ColumnHeaderStyle.Nonclickable;
            playerList.BorderStyle = BorderStyle.None;
            playerList.BackColor = Theme.Field;
            playerList.ForeColor = Theme.Text;
            playerList.OwnerDraw = true;
            playerList.Columns.Add("Name", 166);
            playerList.Columns.Add("Level", 124);
            playerList.Columns.Add("HP", 56);
            playerList.Columns.Add("Ping", 64);
            playerList.DrawColumnHeader += (s, e) =>
            {
                using (var b = new SolidBrush(Theme.PanelHi)) e.Graphics.FillRectangle(b, e.Bounds);
                TextRenderer.DrawText(e.Graphics, e.Header.Text, Theme.UiBold, Rectangle.Inflate(e.Bounds, -4, 0), Theme.Accent,
                    TextFormatFlags.VerticalCenter | TextFormatFlags.Left);
            };
            playerList.DrawItem += (s, e) => { };
            playerList.DrawSubItem += (s, e) =>
            {
                var pv = e.Item.Tag as PlayerView;
                var color = Theme.Text;
                if (e.ColumnIndex == 0 && pv != null && pv.IsYou) color = Theme.Accent;
                else if (e.ColumnIndex == 2 && pv != null)
                {
                    if (pv.CoopState == "down" || pv.CoopState == "dead") color = Theme.Bad;
                    else if (pv.HealthPct < 75) color = Theme.Accent;
                    else color = Theme.Good;
                }
                TextRenderer.DrawText(e.Graphics, e.SubItem.Text, Theme.Ui, Rectangle.Inflate(e.Bounds, -4, 0), color,
                    TextFormatFlags.VerticalCenter | TextFormatFlags.Left | TextFormatFlags.EndEllipsis);
            };
            playersBox.Controls.Add(playerList);
            Controls.Add(playersBox);

            // chat
            var chat = Theme.Section("Chat", new Rectangle(450, 272, 430, 168));
            chatBox.SetBounds(10, 26, 410, 100);
            chatInput.SetBounds(10, 134, 330, 22);
            chatInput.MaxLength = 120;
            chatSend.SetBounds(346, 132, 74, 26);
            chatSend.Click += (s, e) => SendChat();
            chatInput.KeyDown += (s, e) => { if (e.KeyCode == Keys.Enter) { e.SuppressKeyPress = true; SendChat(); } };
            chat.Controls.AddRange(new Control[] { chatBox, chatInput, chatSend });
            Controls.Add(chat);

            // log
            var log = Theme.Section("Log", new Rectangle(450, 450, 430, 310));
            logBox.SetBounds(10, 26, 410, 274);
            log.Controls.Add(logBox);
            Controls.Add(log);
        }

        static void StyleLink(LinkLabel link)
        {
            link.LinkColor = Theme.Accent;
            link.ActiveLinkColor = Theme.Text;
            link.BackColor = Color.Transparent;
        }

        void LoadSettings()
        {
            loadingSettings = true;
            nameBox.Text = settings.Name;
            portBox.Text = settings.Port.ToString();
            upnpCheck.Checked = settings.Upnp;
            RefreshRecentJoins();
            joinBox.Text = settings.JoinAddress;
            novrCheck.Checked = settings.NoVR;
            windowedCheck.Checked = settings.Windowed;
            loadingSettings = false;
            SyncOptionChecks();
        }

        void SyncOptionChecks()
        {
            loadingSettings = true;
            nameTagsCheck.Checked = settings.NameTags;
            playerListCheck.Checked = settings.PlayerList;
            chatFeedCheck.Checked = settings.ChatFeed;
            zoneOutlinesCheck.Checked = settings.ZoneOutlines;
            vrBodyCheck.Checked = settings.VrBody;
            vrOpacityInput.Value = Math.Max(0, Math.Min(100, settings.VrBodyOpacity));
            vrOpacityInput.Enabled = settings.VrBody;
            shareResinCheck.Checked = settings.ShareResin;
            vrPanelCheck.Checked = settings.VrPanel;
            coopReviveCheck.Checked = settings.CoopRevive;
            shareAmmoCheck.Checked = settings.ShareAmmo;
            voiceEnableCheck.Checked = settings.VoiceEnabled;
            voiceMuteCheck.Checked = settings.VoiceMuted;
            voicePosCheck.Checked = settings.VoicePositional;
            voicePttCheck.Checked = settings.VoicePtt;
            voicePttCheck.Text = "PTT (" + VoiceSettingsForm.PttShortLabel(settings.VoicePttKey) + ")";
            voiceVolInput.Value = Math.Max(0, Math.Min(200, settings.VoiceVolume));
            int micIdx = VoiceEngine.ResolveDeviceIndex(VoiceEngine.GetInputDevices(), settings.VoiceInputDevice, settings.VoiceInputName) + 1;
            if (micIdx >= 0 && micIdx < voiceMicCombo.Items.Count) voiceMicCombo.SelectedIndex = micIdx;
            UpdateVoiceControlEnable();
            loadingSettings = false;
        }

        void PopulateVoiceDevices()
        {
            voiceMicCombo.Items.Clear();
            voiceMicCombo.Items.Add("Default mic");
            foreach (var d in VoiceEngine.GetInputDevices()) voiceMicCombo.Items.Add(d);
            voiceMicCombo.SelectedIndex = 0;
        }

        void UpdateVoiceControlEnable()
        {
            bool on = voiceEnableCheck.Checked;
            voiceMuteCheck.Enabled = on;
            voicePosCheck.Enabled = on;
            voicePttCheck.Enabled = on;
            voiceVolInput.Enabled = on;
            voiceMicCombo.Enabled = on;
            voiceTestBtn.Enabled = on;
            if (!on && voice.LoopbackTest)
            {
                voice.LoopbackTest = false;
                voiceTestBtn.Text = "Test";
            }
        }

        void RefreshRecentJoins()
        {
            var cur = joinBox.Text;
            joinBox.Items.Clear();
            foreach (var j in settings.RecentJoins) joinBox.Items.Add(j);
            joinBox.Text = cur;
        }

        void ApplyVoiceUi()
        {
            UpdateVoiceControlEnable();
            SaveSettings();
            voice.ApplyConfig(settings.ToVoiceConfig());
            session.ApplyPrefs();
        }

        void ToggleVoiceMute()
        {
            settings.VoiceMuted = !settings.VoiceMuted;
            settings.Save();
            SyncOptionChecks();
            voice.SetMuted(settings.VoiceMuted);
            session.ApplyPrefs();
        }

        void OpenVoiceSettings()
        {
            using (var dlg = new VoiceSettingsForm(settings))
            {
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    SyncOptionChecks();
                    voice.ApplyConfig(settings.ToVoiceConfig());
                    session.ApplyPrefs();
                }
            }
        }

        void OpenConsole()
        {
            if (!consoleForm.Visible) consoleForm.Show(this);
            else consoleForm.BringToFront();
            consoleForm.FocusInput();
        }

        void SaveSettings()
        {
            settings.Name = nameBox.Text.Trim();
            if (int.TryParse(portBox.Text, out var port) && port > 0 && port < 65536) settings.Port = port;
            settings.Upnp = upnpCheck.Checked;
            settings.JoinAddress = joinBox.Text.Trim();
            if (novrCheck.Enabled) settings.NoVR = novrCheck.Checked;
            settings.Windowed = windowedCheck.Checked;
            settings.NameTags = nameTagsCheck.Checked;
            settings.PlayerList = playerListCheck.Checked;
            settings.ChatFeed = chatFeedCheck.Checked;
            settings.ZoneOutlines = zoneOutlinesCheck.Checked;
            settings.VrBody = vrBodyCheck.Checked;
            settings.VrBodyOpacity = (int)vrOpacityInput.Value;
            settings.ShareResin = shareResinCheck.Checked;
            settings.VrPanel = vrPanelCheck.Checked;
            settings.CoopRevive = coopReviveCheck.Checked;
            settings.ShareAmmo = shareAmmoCheck.Checked;
            settings.VoiceEnabled = voiceEnableCheck.Checked;
            settings.VoiceMuted = voiceMuteCheck.Checked;
            settings.VoicePositional = voicePosCheck.Checked;
            settings.VoicePtt = voicePttCheck.Checked;
            settings.VoiceVolume = (int)voiceVolInput.Value;
            settings.VoiceInputDevice = voiceMicCombo.SelectedIndex - 1;
            settings.VoiceInputName = voiceMicCombo.SelectedIndex > 0 ? (voiceMicCombo.SelectedItem as string ?? "") : "";
            settings.Save();
        }

        // ------------------------------------------------------------------ actions

        void ToggleHost()
        {
            if (session.Active)
            {
                LeaveSession();
                return;
            }
            if (!int.TryParse(portBox.Text, out var port) || port < 1 || port > 65535)
            {
                AddLog("Enter a port number between 1 and 65535.", Theme.Bad);
                return;
            }
            SaveSettings();
            joinCode = JoinProof.NewCode();
            session.Host(nameBox.Text, port, hostPwBox.Text, joinCode);
            var lan = Upnp.LocalIp();
            ShowShare($"{lan}:{port}", IsPrivate(lan) ? "Same network: " : "Friends join with: ");
            if (upnpCheck.Checked)
            {
                AddLog("Asking your router to open port " + port + "...", Theme.Muted);
                Task.Run(() =>
                {
                    var ip = Upnp.Open(port, out var error);
                    Ui(() =>
                    {
                        if (ip != null && ip != "?")
                        {
                            mappedPort = port;
                            ShowShare($"{ip}:{port}", "Friends join with: ");
                            AddLog($"Port {port} is open. Friends can join with {ip}:{port}", Theme.Good);
                        }
                        else
                        {
                            AddLog($"Couldn't open the port automatically ({error ?? "no external IP"}). " +
                                   $"Forward TCP port {port} to {lan} in your router, or play over a VPN like Tailscale/ZeroTier/Radmin.", Theme.Bad);
                            publicIpLink.Visible = true;
                        }
                    });
                });
            }
            else
            {
                AddLog($"Friends on your network can join with {lan}:{port}. For internet play forward TCP port {port} to this PC.", Theme.Muted);
                publicIpLink.Visible = true;
            }
            if (!GamePaths.GameRunning() && !suppressAutoLaunch) LaunchGame();
        }

        static bool IsPrivate(string ip)
        {
            var p = ip.Split('.');
            if (p.Length != 4 || !int.TryParse(p[0], out var a) || !int.TryParse(p[1], out var b)) return true;
            return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b <= 31) || (a == 100 && b >= 64 && b <= 127);
        }

        void ShowShare(string address, string prefix)
        {
            // the join code goes with the address: without it nobody gets in
            shareAddress = joinCode != null ? address + "#" + joinCode : address;
            shareLabel.Text = prefix + shareAddress;
            copyButton.Visible = true;
        }

        void ShowPublicIp()
        {
            publicIpLink.Enabled = false;
            Task.Run(() =>
            {
                string ip = null;
                try
                {
                    ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
                    using (var wc = new WebClient()) ip = wc.DownloadString("https://api.ipify.org").Trim();
                }
                catch (Exception) { }
                Ui(() =>
                {
                    publicIpLink.Enabled = true;
                    if (ip == null) { AddLog("Couldn't look up your public IP.", Theme.Bad); return; }
                    publicIpLink.Visible = false;
                    ShowShare($"{ip}:{settings.Port}", "Internet: ");
                    AddLog($"Your public address is {ip}:{settings.Port} (works once the port is forwarded).", Theme.Muted);
                });
            });
        }

        void DoJoin()
        {
            if (session.Active)
            {
                AddLog("Leave the current session first.", Theme.Bad);
                return;
            }
            SaveSettings();
            settings.RecordRecentJoin(joinBox.Text);
            RefreshRecentJoins();
            session.Join(nameBox.Text, joinBox.Text, joinPwBox.Text);
            if (!GamePaths.GameRunning() && !suppressAutoLaunch) LaunchGame();
        }

        void LeaveSession()
        {
            speakingMap.Clear();
            session.Stop();
            if (mappedPort != 0)
            {
                var p = mappedPort;
                mappedPort = 0;
                Task.Run(() => Upnp.Close(p));
            }
            shareLabel.Text = "";
            shareAddress = null;
            joinCode = null;
            copyButton.Visible = false;
            publicIpLink.Visible = false;
        }

        void LaunchGame()
        {
            if (GamePaths.GameRunning())
            {
                if (!game.Connected)
                    AddLog("Half-Life: Alyx is already running but wasn't started from here, so the mod can't talk to it. Close the game and press Launch.", Theme.Bad);
                else
                    AddLog("The game is already running.", Theme.Muted);
                return;
            }
            SaveSettings();
            try
            {
                if (ModFiles.ModInstalled(hla)) ModFiles.EnsureHook(hla);
                if (ModFiles.NoVRInstalled(hla))
                {
                    ModFiles.EnsureNoVRSearchPaths(hla);
                    ModFiles.EnsureNoVRUseHook(hla);
                    ModFiles.EnsureHud(hla);
                    ModFiles.SetAutoReload(hla, settings.AutoReload);
                }
            }
            catch (Exception e)
            {
                AddLog("Couldn't check the game files: " + e.Message, Theme.Bad);
            }
            var screen = Screen.PrimaryScreen.Bounds;
            var opts = new LaunchOptions
            {
                NoVR = novrCheck.Enabled && novrCheck.Checked,
                Windowed = windowedCheck.Checked,
                Width = screen.Width,
                Height = screen.Height,
                VConPort = settings.VConPort,
                Extra = settings.ExtraArgs,
            };
            try
            {
                var args = GameLink.Launch(hla, opts);
                AddLog("Starting Half-Life: Alyx " + args, Theme.Muted);
            }
            catch (Exception e)
            {
                AddLog("Couldn't start the game through Steam: " + e.Message, Theme.Bad);
            }
        }

        void SendChat()
        {
            var text = chatInput.Text.Trim();
            if (text.Length == 0) return;
            if (!session.Active)
            {
                AddLog("Host or join a game to chat.", Theme.Muted);
                return;
            }
            session.SendChat(text);
            chatInput.Clear();
        }

        // ------------------------------------------------------------------ updates

        /// <summary>Asks GitHub for the versions out there (in the background), then runs <paramref name="then"/>.</summary>
        void CheckForUpdates(Action then)
        {
            if (checking) return;
            checking = true;
            nextUpdateCheck = DateTime.UtcNow.AddMinutes(30);
            Task.Run(() =>
            {
                List<Release> list = null;
                string error = null;
                try { list = Updater.FetchReleases(); }
                catch (Exception e) { error = e.Message; }
                Ui(() =>
                {
                    checking = false;
                    if (list != null)
                    {
                        releases = list;
                        updateError = null;
                        var found = Updater.Newer(list);
                        if (found != null && (newer == null || found.Version != newer.Version))
                            AddLog($"Alyx MP v{found.Version} is out." + (settings.AutoUpdate
                                ? " It installs by itself once the game is closed and you're not in a session."
                                : " Press Update at the top to install it."), Theme.Accent);
                        newer = found;
                    }
                    else updateError = error;
                    ShowUpdateBanner();
                    then?.Invoke();
                });
            });
        }

        void ShowUpdateBanner()
        {
            updateBanner.Visible = newer != null;
            if (newer == null || updating) return;
            updateLabel.Text = "UPDATE AVAILABLE: v" + newer.Version;
            updateButton.Enabled = true;
        }

        void ShowUpdates()
        {
            if (releases.Count == 0 && !checking)
            {
                // nothing fetched yet (offline at startup?): try now, then show it
                updatesLink.Enabled = false;
                CheckForUpdates(() =>
                {
                    updatesLink.Enabled = true;
                    ShowUpdates();
                });
                return;
            }
            using (var f = new UpdatesForm(settings, releases, newer, updateError, () => StartUpdate(false)))
                f.ShowDialog(this);
        }

        /// <summary>Automatic updates: install the new version when nothing is going on.</summary>
        void MaybeAutoUpdate(bool gameRunning)
        {
            if (!settings.AutoUpdate || newer == null || updating || gameRunning || session.Active) return;
            if (autoTried == newer.Version) return;   // once per version (it failed, or setup was closed)
            autoTried = newer.Version;
            StartUpdate(true);
        }

        async void StartUpdate(bool auto)
        {
            var r = newer;
            if (r == null || updating) return;
            if (GamePaths.GameRunning())
            {
                AddLog("Close Half-Life: Alyx first, then press Update.", Theme.Bad);
                return;
            }
            if (session.Active && !auto && MessageBox.Show(this,
                    "Updating restarts the launcher, which ends your session. Update now?", "Alyx Multiplayer",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes)
                return;
            updating = true;
            updateButton.Enabled = false;
            updateLabel.Text = $"DOWNLOADING v{r.Version}...";
            AddLog($"Downloading Alyx MP v{r.Version}...", Theme.Muted);
            try
            {
                var setup = await Updater.Download(r, pct => Ui(() =>
                {
                    if (updating) updateLabel.Text = $"DOWNLOADING v{r.Version}   {pct}%";
                }));
                AddLog("Installing the update. The launcher opens again when it's done.", Theme.Good);
                Updater.StartSetup(setup, hla);
                Close();
            }
            catch (Exception e)
            {
                updating = false;
                AddLog("Couldn't update: " + e.Message, Theme.Bad);
                updateLabel.Text = "UPDATE FAILED - TRY AGAIN";
                updateButton.Enabled = true;
            }
        }

        // ------------------------------------------------------------------ status

        void RefreshState()
        {
            bool running = GamePaths.GameRunning();
            if (!running) SetStatus(gameStatus, "Game: not running", Theme.Muted);
            else if (!game.Connected) SetStatus(gameStatus, "Game: running (not linked)", Theme.Bad);
            else if (game.Map == null || game.Map == "startup") SetStatus(gameStatus, "Game: main menu", Theme.Text);
            else SetStatus(gameStatus, "Game: " + game.Map, Theme.Good);

            if (!game.Connected) SetStatus(modStatus, "Mod: -", Theme.Muted);
            else if (game.ModReady) SetStatus(modStatus, "Mod: loaded " + (game.ModVersion == ModFiles.Version ? ModFiles.Label : game.ModVersion), Theme.Good);
            else SetStatus(modStatus, "Mod: loading...", Theme.Text);

            SetStatus(sessionStatus, session.Status, session.Active ? Theme.Good : Theme.Muted);

            hostButton.Text = session.Active && session.IsHost ? "STOP HOSTING" : "START HOSTING";
            hostButton.Enabled = !session.Active || session.IsHost;
            joinButton.Enabled = !session.Active;
            leaveButton.Enabled = session.Active;
            resyncButton.Enabled = session.Active;
            resyncButton.Text = session.IsHost ? "SEND MY WORLD TO ALL" : "RESYNC MY WORLD";
            launchButton.Enabled = !running;
            launchButton.Text = running ? "GAME IS RUNNING" : "LAUNCH HALF-LIFE: ALYX";

            if (nextUpdateCheck != default(DateTime) && DateTime.UtcNow > nextUpdateCheck) CheckForUpdates(null);
            MaybeAutoUpdate(running);

            var rows = session.Players;
            if (playerList.Items.Count != rows.Count || rows.Where((p, i) => !SameRow(playerList.Items[i], p)).Any())
            {
                playerList.BeginUpdate();
                playerList.Items.Clear();
                foreach (var p in rows)
                {
                    var name = p.Name + (p.IsYou && p.IsHost ? " (you, host)" : p.IsYou ? " (you)" : p.IsHost ? " (host)" : "");
                    var hp = p.CoopState == "down" ? "DOWN" : p.CoopState == "dead" ? "DEAD" : p.HealthPct + "%";
                    var item = new ListViewItem(new[] { name, p.Map ?? "-", hp, p.Ping >= 0 ? p.Ping + " ms" : "" }) { Tag = p };
                    playerList.Items.Add(item);
                }
                playerList.EndUpdate();
            }

            consoleForm.UpdateTelemetry(new ConsoleTelemetry
            {
                Role = !session.Active ? "IDLE" : session.IsHost ? "HOST" : "CLIENT",
                Map = game.Map ?? "-",
                Proto = Session.Proto,
                SessionActive = session.Active,
                IsHost = session.IsHost,
                GameConnected = game.Connected,
                VoiceState = voice.TransportLabel,
                VoiceEnabled = voice.Enabled,
                VoiceMuted = voice.Muted,
                MicLevel = voice.LastMicLevel,
                VadThreshold = voice.VadThreshold,
                VoiceDiagSummary = $"UDP={voice.LocalUdpPort} Br={voice.Bitrate / 1000}kbps",
                Players = rows.Select(p => new ConsolePlayerInfo
                {
                    Id = p.Id,
                    Name = p.Name,
                    Map = p.Map,
                    PingMs = p.Ping,
                    HealthPct = p.HealthPct,
                    CoopState = p.CoopState,
                    IsYou = p.IsYou,
                    IsHost = p.IsHost,
                    IsSpeaking = speakingMap.TryGetValue(p.Id, out var spk) && spk,
                }).ToList(),
            });
        }

        static bool SameRow(ListViewItem item, PlayerView p) =>
            item.Tag is PlayerView old && old.Id == p.Id && old.Name == p.Name && old.Map == p.Map && old.Ping == p.Ping
            && old.HealthPct == p.HealthPct && old.CoopState == p.CoopState && old.IsHost == p.IsHost;

        static void SetStatus(Label label, string text, Color color)
        {
            if (label.Text != text) label.Text = text;
            if (label.ForeColor != color) label.ForeColor = color;
        }

        // (development: set ALYXMP_LOG to a file path and the log is written there too)
        static readonly string DevLog = Environment.GetEnvironmentVariable("ALYXMP_LOG");

        void AddLog(string text, Color color)
        {
            var line = DateTime.Now.ToString("HH:mm:ss  ") + text;
            Theme.AppendLine(logBox, line, color);
            consoleForm.AppendLog(line);
            if (string.IsNullOrEmpty(DevLog)) return;
            try { System.IO.File.AppendAllText(DevLog, line + Environment.NewLine); } catch (Exception) { }
        }

        void Ui(Action a)
        {
            if (IsDisposed || !IsHandleCreated) return;
            try { BeginInvoke(a); } catch (Exception) { }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            SaveSettings();
            refresh.Stop();
            LeaveSession();
            voice.Dispose();
            session.Dispose();
            consoleForm.HideOnUserClose = false;
            consoleForm.Close();
            consoleForm.Dispose();
            chatOverlay.Dispose();
            menuKeys.Dispose();
            base.OnFormClosing(e);
        }
    }
}
