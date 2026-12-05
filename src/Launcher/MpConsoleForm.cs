using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Drawing;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Windows.Forms;

namespace AlyxMP
{
    enum ConsoleCategory
    {
        All = 0,
        Net = 1,
        Game = 2,
        Voice = 3,
        Errors = 4,
    }

    sealed class ConsolePlayerInfo
    {
        public int Id { get; set; }
        public string Name { get; set; }
        public string Map { get; set; }
        public int PingMs { get; set; } = -1;
        public int HealthPct { get; set; } = 100;
        public string CoopState { get; set; } = "ok";
        public bool IsYou { get; set; }
        public bool IsHost { get; set; }
        public bool IsSpeaking { get; set; }
    }

    sealed class ConsoleTelemetry
    {
        public string Role { get; set; } = "IDLE";               // "HOST", "CLIENT", "IDLE"
        public string Map { get; set; } = "-";
        public int Proto { get; set; } = 6;
        public bool SessionActive { get; set; }
        public bool IsHost { get; set; }
        public bool GameConnected { get; set; }
        public string VoiceState { get; set; } = "Off";          // "UDP", "TCP Relay", "UDP+TCP", "Muted", "Off"
        public bool VoiceEnabled { get; set; }
        public bool VoiceMuted { get; set; }
        public float MicLevel { get; set; }
        public float VadThreshold { get; set; } = 0.015f;
        public string VoiceDiagSummary { get; set; } = "";
        public IReadOnlyList<ConsolePlayerInfo> Players { get; set; } = Array.Empty<ConsolePlayerInfo>();
    }

    /// <summary>
    /// Dedicated AlyxMP multiplayer console: live telemetry strip, player/ping pills, voice meter,
    /// quick co-op actions, category-filtered 2000-line ring-buffered rich log, and command box
    /// with Up/Down history supporting AlyxMP slash commands and raw Source 2 console commands.
    /// </summary>
    sealed class MpConsoleForm : Form
    {
        public const int MaxLogLines = 2000;
        const int MaxCommandHistory = 100;
        const int FlushBatchLimit = 250;

        static readonly Color ColNet = Color.FromArgb(123, 200, 246);
        static readonly Color ColGame = Color.FromArgb(185, 220, 142);
        static readonly Color ColVoice = Color.FromArgb(111, 214, 200);
        static readonly Color ColWarn = Color.FromArgb(242, 190, 75);
        static readonly Color ColPillBg = Color.FromArgb(42, 43, 39);

        static readonly string[] KnownSlashCommands =
        {
            "/tp", "/stuck", "/unstuck", "/rally", "/gather", "/toss", "/panel", "/checkpoint", "/give",
            "/map", "/ping", "/resync", "/save", "/kick", "/help", "/clear",
        };

        static readonly Regex LeadingTimestampRx = new Regex(@"^\d{2}:\d{2}:\d{2}(?:\.\d{3})?\s+", RegexOptions.Compiled);

        // ---- External wiring events ----
        /// <summary>Quick action button clicked: "resync", "save", "checkpoint", "unstuck", "voicemute", "diagnostics".</summary>
        public event Action<string> ActionRequested;
        /// <summary>AlyxMP slash command submitted (e.g. "/tp Alice", "/kick Bob").</summary>
        public event Action<string> SlashCommandSubmitted;
        /// <summary>Raw Source 2 game console command submitted (leading '&gt;' stripped).</summary>
        public event Action<string> RawConsoleCommandSubmitted;
        /// <summary>Optional supplier appended to Copy Diagnostics output (e.g. voice packet counters).</summary>
        public Func<string> ExtraDiagnosticsProvider { get; set; }

        /// <summary>When true, clicking the window X button hides the console instead of destroying history.</summary>
        public bool HideOnUserClose { get; set; } = true;

        // ---- Telemetry & thread-safe queues ----
        readonly ConcurrentQueue<LogEntry> incoming = new ConcurrentQueue<LogEntry>();
        readonly Queue<LogEntry> ring = new Queue<LogEntry>(MaxLogLines + 16);
        readonly List<string> cmdHistory = new List<string>();
        int historyIndex = -1;
        string historyDraft = "";

        volatile ConsoleTelemetry pendingTelemetry;
        ConsoleTelemetry currentTelemetry = new ConsoleTelemetry();
        volatile float pendingMicLevel = -1f;
        string lastPlayersSignature = "";

        ConsoleCategory activeFilter = ConsoleCategory.All;
        int displayedLines;
        readonly Timer flushTimer = new Timer { Interval = 33 };

        // ---- Controls ----
        readonly Panel telemetryPanel = new Panel();
        readonly Label rolePill = new Label();
        readonly Label gamePill = new Label();
        readonly Label voicePill = new Label();
        readonly MicLevelBar micBar = new MicLevelBar();
        readonly Button muteBtn;

        readonly FlowLayoutPanel playersFlow = new FlowLayoutPanel();
        readonly FlowLayoutPanel actionsFlow = new FlowLayoutPanel();
        readonly Button resyncBtn;
        readonly Button saveBtn;
        readonly Button checkpointBtn;
        readonly Button unstuckBtn;
        readonly Button rallyBtn;
        readonly Button diagBtn;

        readonly Panel filterPanel = new Panel();
        readonly Dictionary<ConsoleCategory, Button> filterButtons = new Dictionary<ConsoleCategory, Button>();
        readonly CheckBox autoScrollCheck;
        readonly Button clearBtn;
        readonly Label countLabel;

        readonly RichTextBox logBox;
        readonly Panel inputPanel = new Panel();
        readonly Label promptLabel;
        readonly TextBox cmdInput;
        readonly Button sendBtn;

        public MpConsoleForm()
        {
            if (Theme.Ui == null) Theme.Init();

            Text = "AlyxMP - Multiplayer Console";
            AutoScaleMode = AutoScaleMode.None;
            Theme.Apply(this);
            StartPosition = FormStartPosition.CenterParent;
            MinimumSize = new Size(Theme.Px(840), Theme.Px(480));
            ClientSize = new Size(Theme.Px(980), Theme.Px(640));
            try { Icon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch (Exception) { }

            muteBtn = MakeSmallButton("Mute");
            resyncBtn = MakeActionButton("Resync World", "resync");
            saveBtn = MakeActionButton("Save Co-op", "save");
            checkpointBtn = MakeActionButton("Checkpoint", "checkpoint");
            unstuckBtn = MakeActionButton("Unstuck", "unstuck");
            rallyBtn = MakeActionButton("Rally Flare", "rally");
            diagBtn = MakeSmallButton("Copy Diagnostics");
            diagBtn.AutoSize = true;
            diagBtn.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            diagBtn.MinimumSize = new Size(Theme.Px(110), Theme.Px(26));
            diagBtn.Padding = new Padding(Theme.Px(8), 0, Theme.Px(8), 0);
            diagBtn.Margin = new Padding(0, 0, Theme.Px(6), 0);
            autoScrollCheck = Theme.Check("Auto-scroll", true);
            clearBtn = MakeSmallButton("Clear");
            countLabel = Theme.Label("0 / " + MaxLogLines, Theme.Mono, Theme.Muted);
            logBox = BuildLogBox();
            promptLabel = Theme.Label(">", Theme.Big, Theme.Accent);
            cmdInput = Theme.TextBox();
            sendBtn = Theme.Button("Send", true);

            BuildLayout();
            WireEvents();
            ApplyTelemetryUi(currentTelemetry);
            UpdateFilterStyles();

            flushTimer.Tick += (s, e) => OnUiTick();
            flushTimer.Start();
        }

        // ---- Public thread-safe API ----

        /// <summary>Thread-safe log append with automatic tag/category classification and UI batching.</summary>
        public void AppendLog(string line)
        {
            if (string.IsNullOrEmpty(line)) return;
            var cat = ClassifyLine(line, out var color);
            EnqueueEntry(line, cat, color);
        }

        /// <summary>Thread-safe log append with explicit category and optional color override.</summary>
        public void AppendLog(string line, ConsoleCategory category, Color? customColor = null)
        {
            if (string.IsNullOrEmpty(line)) return;
            var color = customColor ?? ColorForCategory(category, line);
            EnqueueEntry(line, category, color);
        }

        /// <summary>Thread-safe update of the top telemetry bar, player/ping pills, and voice status.</summary>
        public void UpdateTelemetry(ConsoleTelemetry snapshot)
        {
            if (snapshot == null) return;
            pendingTelemetry = snapshot;
        }

        /// <summary>Thread-safe fast-path update for the live microphone level meter (0..1).</summary>
        public void SetMicLevel(float level)
        {
            pendingMicLevel = level < 0f ? 0f : (level > 1f ? 1f : level);
        }

        /// <summary>Clears both the visible log box and the 2000-line history ring.</summary>
        public void ClearLogs()
        {
            if (IsDisposed) return;
            if (InvokeRequired)
            {
                try { BeginInvoke((Action)ClearLogs); } catch (Exception) { }
                return;
            }
            while (incoming.TryDequeue(out _)) { }
            ring.Clear();
            displayedLines = 0;
            logBox.Clear();
            UpdateCountLabel();
        }

        /// <summary>Focuses the command input box when showing or activating the console.</summary>
        public void FocusInput()
        {
            if (IsDisposed) return;
            if (InvokeRequired)
            {
                try { BeginInvoke((Action)FocusInput); } catch (Exception) { }
                return;
            }
            cmdInput.Focus();
        }

        // ---- Layout ----
        void BuildLayout()
        {
            SuspendLayout();

            int pad = Theme.Px(10);

            // Top container: Telemetry strip + Players strip + Quick Actions strip
            var topStack = new Panel
            {
                Dock = DockStyle.Top,
                AutoSize = true,
                AutoSizeMode = AutoSizeMode.GrowAndShrink,
                BackColor = Theme.Panel,
                Padding = new Padding(pad, Theme.Px(8), pad, Theme.Px(6)),
            };
            topStack.Paint += (s, e) =>
            {
                using (var pen = new Pen(Theme.Border))
                    e.Graphics.DrawLine(pen, 0, topStack.Height - 1, topStack.Width, topStack.Height - 1);
            };

            // Row 1: Session Role/Map/Proto + Game status + Voice status/Mic bar/Mute
            telemetryPanel.Dock = DockStyle.Top;
            telemetryPanel.Height = Theme.Px(34);
            telemetryPanel.BackColor = Color.Transparent;

            StylePill(rolePill, "IDLE  |  No Session  |  Proto 6", Theme.Muted, Theme.Border);
            rolePill.Dock = DockStyle.Left;

            var leftSpacer = new Panel { Dock = DockStyle.Left, Width = Theme.Px(8), BackColor = Color.Transparent };

            StylePill(gamePill, "GAME: Offline", Theme.Muted, Theme.Border);
            gamePill.Dock = DockStyle.Left;

            var voiceCluster = new FlowLayoutPanel
            {
                Dock = DockStyle.Right,
                AutoSize = true,
                WrapContents = false,
                FlowDirection = FlowDirection.LeftToRight,
                BackColor = Color.Transparent,
                Margin = Padding.Empty,
                Padding = Padding.Empty,
            };

            StylePill(voicePill, "VOICE: Off", Theme.Muted, Theme.Border);
            voicePill.Margin = new Padding(0, Theme.Px(3), Theme.Px(8), 0);

            micBar.Size = new Size(Theme.Px(110), Theme.Px(18));
            micBar.Margin = new Padding(0, Theme.Px(7), Theme.Px(8), 0);

            muteBtn.Height = Theme.Px(26);
            muteBtn.Width = Theme.Px(72);
            muteBtn.Margin = new Padding(0, Theme.Px(3), 0, 0);

            voiceCluster.Controls.Add(voicePill);
            voiceCluster.Controls.Add(micBar);
            voiceCluster.Controls.Add(muteBtn);

            telemetryPanel.Controls.Add(voiceCluster);
            telemetryPanel.Controls.Add(gamePill);
            telemetryPanel.Controls.Add(leftSpacer);
            telemetryPanel.Controls.Add(rolePill);

            // Row 2: Connected Players & Ping Pills
            playersFlow.Dock = DockStyle.Top;
            playersFlow.AutoSize = true;
            playersFlow.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            playersFlow.MinimumSize = new Size(0, Theme.Px(30));
            playersFlow.MaximumSize = new Size(0, Theme.Px(68));
            playersFlow.WrapContents = true;
            playersFlow.BackColor = Color.Transparent;
            playersFlow.Padding = new Padding(0, Theme.Px(4), 0, Theme.Px(2));

            // Row 3: Quick Actions
            actionsFlow.Dock = DockStyle.Top;
            actionsFlow.Height = Theme.Px(34);
            actionsFlow.WrapContents = false;
            actionsFlow.BackColor = Color.Transparent;
            actionsFlow.Padding = new Padding(0, Theme.Px(4), 0, 0);

            actionsFlow.Controls.Add(resyncBtn);
            actionsFlow.Controls.Add(saveBtn);
            actionsFlow.Controls.Add(checkpointBtn);
            actionsFlow.Controls.Add(unstuckBtn);
            actionsFlow.Controls.Add(rallyBtn);
            actionsFlow.Controls.Add(diagBtn);

            // Dock.Top stacks bottom-to-top in Controls collection order
            topStack.Controls.Add(actionsFlow);
            topStack.Controls.Add(playersFlow);
            topStack.Controls.Add(telemetryPanel);

            // Filter Strip (above log view)
            filterPanel.Dock = DockStyle.Top;
            filterPanel.Height = Theme.Px(36);
            filterPanel.BackColor = Theme.Back;
            filterPanel.Padding = new Padding(pad, Theme.Px(5), pad, Theme.Px(4));

            var filterLeft = new FlowLayoutPanel
            {
                Dock = DockStyle.Left,
                AutoSize = true,
                WrapContents = false,
                BackColor = Color.Transparent,
                Margin = Padding.Empty,
            };
            AddFilterButton(filterLeft, ConsoleCategory.All, "All");
            AddFilterButton(filterLeft, ConsoleCategory.Net, "Net/Sync");
            AddFilterButton(filterLeft, ConsoleCategory.Game, "Game/Mod");
            AddFilterButton(filterLeft, ConsoleCategory.Voice, "Voice");
            AddFilterButton(filterLeft, ConsoleCategory.Errors, "Errors");

            var filterRight = new FlowLayoutPanel
            {
                Dock = DockStyle.Right,
                AutoSize = true,
                WrapContents = false,
                BackColor = Color.Transparent,
                Margin = Padding.Empty,
            };
            countLabel.Margin = new Padding(0, Theme.Px(5), Theme.Px(12), 0);
            autoScrollCheck.Margin = new Padding(0, Theme.Px(2), Theme.Px(10), 0);
            clearBtn.Height = Theme.Px(24);
            clearBtn.Width = Theme.Px(62);
            clearBtn.Margin = new Padding(0, Theme.Px(1), 0, 0);
            filterRight.Controls.Add(countLabel);
            filterRight.Controls.Add(autoScrollCheck);
            filterRight.Controls.Add(clearBtn);

            filterPanel.Controls.Add(filterRight);
            filterPanel.Controls.Add(filterLeft);

            // Bottom Command Input Strip
            inputPanel.Dock = DockStyle.Bottom;
            inputPanel.Height = Theme.Px(46);
            inputPanel.BackColor = Theme.Panel;
            inputPanel.Padding = new Padding(pad, Theme.Px(8), pad, Theme.Px(8));
            inputPanel.Paint += (s, e) =>
            {
                using (var pen = new Pen(Theme.Border))
                    e.Graphics.DrawLine(pen, 0, 0, inputPanel.Width, 0);
            };

            promptLabel.Dock = DockStyle.Left;
            promptLabel.AutoSize = false;
            promptLabel.Width = Theme.Px(22);
            promptLabel.TextAlign = ContentAlignment.MiddleCenter;

            cmdInput.Dock = DockStyle.Fill;
            cmdInput.Font = Theme.Mono;
            cmdInput.Margin = new Padding(Theme.Px(4), 0, Theme.Px(8), 0);

            var sendWrap = new Panel
            {
                Dock = DockStyle.Right,
                Width = Theme.Px(90),
                Padding = new Padding(Theme.Px(8), 0, 0, 0),
                BackColor = Color.Transparent,
            };
            sendBtn.Dock = DockStyle.Fill;
            sendWrap.Controls.Add(sendBtn);

            inputPanel.Controls.Add(cmdInput);
            inputPanel.Controls.Add(promptLabel);
            inputPanel.Controls.Add(sendWrap);

            // Center Log Container with 1px VGUI border
            var logHost = new Panel
            {
                Dock = DockStyle.Fill,
                BackColor = Theme.Back,
                Padding = new Padding(pad, 0, pad, Theme.Px(8)),
            };
            var logBorder = new Panel
            {
                Dock = DockStyle.Fill,
                BackColor = Theme.Field,
                Padding = new Padding(1),
            };
            logBorder.Paint += (s, e) =>
            {
                using (var pen = new Pen(Theme.Border))
                    e.Graphics.DrawRectangle(pen, 0, 0, logBorder.Width - 1, logBorder.Height - 1);
            };
            logBox.Dock = DockStyle.Fill;
            logBorder.Controls.Add(logBox);
            logHost.Controls.Add(logBorder);

            // Add in WinForms dock order (Fill first, then Bottom, then Top from inner to outer)
            Controls.Add(logHost);
            Controls.Add(inputPanel);
            Controls.Add(filterPanel);
            Controls.Add(topStack);

            ResumeLayout(true);
        }

        RichTextBox BuildLogBox()
        {
            var rtb = Theme.LogBox();
            rtb.WordWrap = true;
            rtb.HideSelection = false;
            rtb.ShortcutsEnabled = true;
            return rtb;
        }

        void AddFilterButton(FlowLayoutPanel host, ConsoleCategory cat, string label)
        {
            var b = MakeSmallButton(label);
            b.AutoSize = true;
            b.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            b.MinimumSize = new Size(Theme.Px(58), Theme.Px(24));
            b.Padding = new Padding(Theme.Px(8), 0, Theme.Px(8), 0);
            b.Margin = new Padding(0, Theme.Px(1), Theme.Px(6), 0);
            b.Click += (s, e) => SetFilter(cat);
            filterButtons[cat] = b;
            host.Controls.Add(b);
        }

        Button MakeActionButton(string label, string actionKey)
        {
            var b = MakeSmallButton(label);
            b.AutoSize = true;
            b.AutoSizeMode = AutoSizeMode.GrowAndShrink;
            b.MinimumSize = new Size(Theme.Px(86), Theme.Px(26));
            b.Padding = new Padding(Theme.Px(8), 0, Theme.Px(8), 0);
            b.Margin = new Padding(0, 0, Theme.Px(6), 0);
            b.Click += (s, e) => ActionRequested?.Invoke(actionKey);
            return b;
        }

        static Button MakeSmallButton(string label)
        {
            var b = Theme.Button(label, false);
            b.Font = Theme.UiBold;
            b.Height = Theme.Px(26);
            return b;
        }

        static void StylePill(Label l, string text, Color fg, Color border)
        {
            l.Text = text;
            l.AutoSize = true;
            l.Font = Theme.UiBold;
            l.ForeColor = fg;
            l.BackColor = ColPillBg;
            l.Padding = new Padding(Theme.Px(8), Theme.Px(5), Theme.Px(8), Theme.Px(5));
            l.Margin = new Padding(0, Theme.Px(2), Theme.Px(6), Theme.Px(2));
            l.Tag = border;
            l.Paint -= PaintPillBorder;
            l.Paint += PaintPillBorder;
        }

        static void PaintPillBorder(object sender, PaintEventArgs e)
        {
            var l = (Label)sender;
            var col = l.Tag is Color c ? c : Theme.Border;
            using (var pen = new Pen(col))
                e.Graphics.DrawRectangle(pen, 0, 0, l.Width - 1, l.Height - 1);
        }

        // ---- Event Wiring ----
        void WireEvents()
        {
            muteBtn.Click += (s, e) => ActionRequested?.Invoke("voicemute");
            diagBtn.Click += (s, e) => CopyDiagnosticsToClipboard();
            clearBtn.Click += (s, e) => ClearLogs();
            sendBtn.Click += (s, e) => SubmitCommandBox();
            autoScrollCheck.CheckedChanged += (s, e) =>
            {
                if (autoScrollCheck.Checked && !logBox.IsDisposed) ScrollToEnd();
            };

            logBox.HandleCreated += (s, e) =>
            {
                if (ring.Count > 0 && displayedLines == 0) RebuildVisibleLog();
            };

            cmdInput.PreviewKeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Tab) e.IsInputKey = true;
            };

            cmdInput.KeyDown += (s, e) =>
            {
                if (e.KeyCode == Keys.Enter)
                {
                    e.SuppressKeyPress = true;
                    SubmitCommandBox();
                }
                else if (e.KeyCode == Keys.Up)
                {
                    e.SuppressKeyPress = true;
                    NavigateHistory(-1);
                }
                else if (e.KeyCode == Keys.Down)
                {
                    e.SuppressKeyPress = true;
                    NavigateHistory(+1);
                }
                else if (e.KeyCode == Keys.Tab)
                {
                    e.SuppressKeyPress = true;
                    TryAutocomplete();
                }
            };
        }

        // ---- Command Box Logic ----
        void SubmitCommandBox()
        {
            var raw = (cmdInput.Text ?? "").Trim();
            if (raw.Length == 0) return;

            cmdInput.Clear();
            RecordHistory(raw);

            if (raw.StartsWith("/"))
            {
                string lower = raw.ToLowerInvariant();
                if (lower == "/help" || lower == "/?")
                {
                    AppendLog("[CMD] " + raw, ConsoleCategory.All, Theme.Accent);
                    PrintHelp();
                    return;
                }
                if (lower == "/clear")
                {
                    ClearLogs();
                    return;
                }

                AppendLog("[CMD] " + raw, ConsoleCategory.All, Theme.Accent);
                SlashCommandSubmitted?.Invoke(raw);
                return;
            }

            string gameCmd = raw.StartsWith(">") ? raw.Substring(1).Trim() : raw;
            if (gameCmd.Length == 0) return;

            AppendLog("[CMD] > " + gameCmd, ConsoleCategory.Game, Theme.Accent);
            if (!currentTelemetry.GameConnected)
                AppendLog("[WARN] Game VConsole is not connected - raw console command may not run.", ConsoleCategory.Errors, ColWarn);

            RawConsoleCommandSubmitted?.Invoke(gameCmd);
        }

        void PrintHelp()
        {
            var lines = new[]
            {
                "--- AlyxMP Console Commands ---",
                "  /tp <player> [to <player>]   Teleport yourself or another player (host)",
                "  /stuck                       Reload into host world next to host",
                "  /unstuck                     Run safe local hull-trace unstuck nudge",
                "  /toss <item>                 Toss shared item (pistol|shotgun|smg|health|grenade|xen)",
                "  /panel [open|close|toggle]   Toggle or control the in-VR world panel",
                "  /checkpoint                  Reload everyone to host's last checkpoint",
                "  /give <item>                 Equip host (multitool|flashlight|pistol|shotgun|smg)",
                "  /map <level>                 Host switches chapter for everyone (e.g. a2_pistol)",
                "  /rally  |  /gather  |  /ping Squad rally flare, host summon, and ping telemetry",
                "  /resync                      Resync world state (host pushes / client requests)",
                "  /save                        Trigger co-op save on host",
                "  /kick <name>                 Disconnect a player from the session (host)",
                "  /clear                       Clear console log output",
                "  /help                        Show this command list",
                "  > <cmd>  (or non-slash)      Send raw Source 2 console command when game connected",
            };
            foreach (var l in lines)
                AppendLog(l, ConsoleCategory.All, Theme.Muted);
        }

        void RecordHistory(string cmd)
        {
            if (cmdHistory.Count == 0 || !string.Equals(cmdHistory[cmdHistory.Count - 1], cmd, StringComparison.Ordinal))
            {
                cmdHistory.Add(cmd);
                if (cmdHistory.Count > MaxCommandHistory) cmdHistory.RemoveAt(0);
            }
            historyIndex = -1;
            historyDraft = "";
        }

        void NavigateHistory(int delta)
        {
            if (cmdHistory.Count == 0) return;
            if (delta < 0)
            {
                if (historyIndex == -1)
                {
                    historyDraft = cmdInput.Text;
                    historyIndex = cmdHistory.Count - 1;
                }
                else if (historyIndex > 0)
                {
                    historyIndex--;
                }
                cmdInput.Text = cmdHistory[historyIndex];
                cmdInput.SelectionStart = cmdInput.Text.Length;
            }
            else if (delta > 0 && historyIndex != -1)
            {
                historyIndex++;
                if (historyIndex >= cmdHistory.Count)
                {
                    historyIndex = -1;
                    cmdInput.Text = historyDraft;
                }
                else
                {
                    cmdInput.Text = cmdHistory[historyIndex];
                }
                cmdInput.SelectionStart = cmdInput.Text.Length;
            }
        }

        void TryAutocomplete()
        {
            string txt = cmdInput.Text ?? "";
            if (!txt.StartsWith("/") || txt.Contains(" ")) return;
            var match = KnownSlashCommands.FirstOrDefault(c => c.StartsWith(txt, StringComparison.OrdinalIgnoreCase));
            if (match != null)
            {
                cmdInput.Text = match + " ";
                cmdInput.SelectionStart = cmdInput.Text.Length;
            }
        }

        // ---- Diagnostics ----
        void CopyDiagnosticsToClipboard()
        {
            if (!incoming.IsEmpty) FlushIncomingBatch();
            var t = currentTelemetry;
            var sb = new StringBuilder(4096);
            sb.AppendLine("=== AlyxMP Diagnostics ===");
            sb.AppendLine($"Time: {DateTime.Now:yyyy-MM-dd HH:mm:ss}");
            sb.AppendLine($"Session: {t.Role} | Active={t.SessionActive} | Proto={t.Proto} | Map={t.Map ?? "-"}");
            sb.AppendLine($"Game VConsole: {(t.GameConnected ? "Connected" : "Offline")}");
            sb.AppendLine($"Voice: {t.VoiceState} | Enabled={t.VoiceEnabled} | Muted={t.VoiceMuted} | {t.VoiceDiagSummary}");
            sb.AppendLine($"Players ({t.Players?.Count ?? 0}):");
            if (t.Players != null)
            {
                foreach (var p in t.Players)
                {
                    string tags = (p.IsYou ? "you" : "") + (p.IsHost ? (p.IsYou ? ",host" : "host") : "");
                    string ping = p.PingMs >= 0 ? p.PingMs + "ms" : "local";
                    sb.AppendLine($"  #{p.Id} {p.Name} ({tags}) map={p.Map ?? "-"} ping={ping}");
                }
            }
            var extra = ExtraDiagnosticsProvider?.Invoke();
            if (!string.IsNullOrWhiteSpace(extra))
            {
                sb.AppendLine("--- Extra ---");
                sb.AppendLine(extra.TrimEnd());
            }
            sb.AppendLine("--- Recent Console Log (last 80) ---");
            var tail = ring.Skip(Math.Max(0, ring.Count - 80));
            foreach (var entry in tail)
                sb.AppendLine($"{entry.Timestamp}  {entry.Text}");

            try
            {
                Clipboard.SetText(sb.ToString());
                AppendLog("[CMD] Diagnostics copied to clipboard.", ConsoleCategory.All, Theme.Good);
            }
            catch (Exception ex)
            {
                AppendLog("[ERR] Failed to copy diagnostics: " + ex.Message, ConsoleCategory.Errors, Theme.Bad);
            }
            ActionRequested?.Invoke("diagnostics");
        }

        // ---- Batched UI Update Tick ----
        void OnUiTick()
        {
            if (IsDisposed) return;

            var snap = pendingTelemetry;
            if (snap != null)
            {
                pendingTelemetry = null;
                ApplyTelemetryUi(snap);
            }

            float mic = pendingMicLevel;
            if (mic >= 0f)
            {
                pendingMicLevel = -1f;
                micBar.SetLevel(mic);
            }

            if (!incoming.IsEmpty)
                FlushIncomingBatch();
        }

        void ApplyTelemetryUi(ConsoleTelemetry t)
        {
            currentTelemetry = t;

            string mapStr = string.IsNullOrEmpty(t.Map) ? "-" : t.Map;
            string roleText = $"{t.Role}  |  {mapStr}  |  Proto {t.Proto}";
            Color roleFg = t.SessionActive ? (t.IsHost ? Theme.Accent : Theme.Good) : Theme.Muted;
            Color roleBorder = t.SessionActive ? (t.IsHost ? Theme.AccentDim : Theme.Good) : Theme.Border;
            UpdatePill(rolePill, roleText, roleFg, roleBorder);

            UpdatePill(gamePill,
                t.GameConnected ? "GAME: Connected" : "GAME: Offline",
                t.GameConnected ? Theme.Good : Theme.Muted,
                t.GameConnected ? Theme.Good : Theme.Border);

            string voiceState = string.IsNullOrEmpty(t.VoiceState) ? "Off" : t.VoiceState;
            string vText = "VOICE: " + voiceState;
            Color vFg = !t.VoiceEnabled ? Theme.Muted : t.VoiceMuted ? Theme.Bad : voiceState.Contains("UDP") ? ColVoice : ColWarn;
            Color vBorder = !t.VoiceEnabled ? Theme.Border : t.VoiceMuted ? Theme.Bad : vFg;
            UpdatePill(voicePill, vText, vFg, vBorder);

            micBar.VadThreshold = t.VadThreshold;
            if (!t.VoiceEnabled || t.VoiceMuted) micBar.SetLevel(0f);
            else if (pendingMicLevel < 0f) micBar.SetLevel(t.MicLevel);

            muteBtn.Enabled = t.VoiceEnabled;
            muteBtn.Text = t.VoiceMuted ? "Unmute" : "Mute";

            resyncBtn.Enabled = t.SessionActive;
            saveBtn.Enabled = t.SessionActive;
            checkpointBtn.Enabled = t.SessionActive && t.IsHost;
            unstuckBtn.Enabled = t.GameConnected;

            RefreshPlayerPills(t.Players);
        }

        static void UpdatePill(Label l, string text, Color fg, Color border)
        {
            bool redraw = false;
            if (l.Text != text) l.Text = text;
            if (l.ForeColor != fg) l.ForeColor = fg;
            if (!(l.Tag is Color old) || old != border)
            {
                l.Tag = border;
                redraw = true;
            }
            if (redraw) l.Invalidate();
        }

        void RefreshPlayerPills(IReadOnlyList<ConsolePlayerInfo> list)
        {
            var players = list ?? Array.Empty<ConsolePlayerInfo>();
            var sigBuilder = new StringBuilder(128);
            foreach (var p in players)
                sigBuilder.Append(p.Id).Append('|').Append(p.Name).Append('|').Append(p.PingMs).Append('|')
                    .Append(p.HealthPct).Append('|').Append(p.CoopState ?? "ok").Append('|')
                    .Append(p.IsYou ? '1' : '0').Append(p.IsHost ? '1' : '0').Append(p.IsSpeaking ? '1' : '0').Append(';');
            string sig = sigBuilder.ToString();
            if (sig == lastPlayersSignature) return;
            lastPlayersSignature = sig;

            playersFlow.SuspendLayout();
            while (playersFlow.Controls.Count > 0)
            {
                var c = playersFlow.Controls[0];
                playersFlow.Controls.RemoveAt(0);
                c.Dispose();
            }
            if (players.Count == 0)
            {
                var empty = Theme.Label("No connected players", Theme.Ui, Theme.Muted);
                empty.Margin = new Padding(Theme.Px(2), Theme.Px(4), 0, Theme.Px(2));
                playersFlow.Controls.Add(empty);
            }
            else
            {
                foreach (var p in players)
                {
                    string role = p.IsYou && p.IsHost ? " (you, host)" : p.IsYou ? " (you)" : p.IsHost ? " (host)" : "";
                    string ping = p.PingMs >= 0 ? $" · {p.PingMs} ms" : " · local";
                    string hpTag = p.CoopState == "down" ? " · DOWN!"
                        : p.CoopState == "dead" ? " · DEAD"
                        : p.HealthPct < 75 ? $" · {p.HealthPct}%" : "";
                    string prefix = p.IsSpeaking ? "● " : "";
                    var pill = new Label();
                    bool hurt = p.CoopState == "down" || p.CoopState == "dead";
                    Color fg = hurt ? Theme.Bad : p.HealthPct < 75 ? ColWarn : p.IsSpeaking ? Theme.Good : (p.IsHost ? Theme.Accent : Theme.Text);
                    Color border = hurt ? Theme.Bad : p.HealthPct < 75 ? ColWarn : p.IsSpeaking ? Theme.Good : (p.IsHost ? Theme.AccentDim : Theme.Border);
                    StylePill(pill, prefix + (p.Name ?? "Player") + role + ping + hpTag, fg, border);
                    pill.Font = Theme.Ui;
                    pill.Padding = new Padding(Theme.Px(7), Theme.Px(3), Theme.Px(7), Theme.Px(3));
                    playersFlow.Controls.Add(pill);
                }
            }
            playersFlow.ResumeLayout(true);
        }

        // ---- Log Ring Buffer & Batched RichTextBox Rendering ----
        void EnqueueEntry(string rawLine, ConsoleCategory cat, Color color)
        {
            string ts;
            string body = rawLine.TrimEnd('\r', '\n');
            var m = LeadingTimestampRx.Match(body);
            if (m.Success)
            {
                ts = m.Value.Trim();
                body = body.Substring(m.Length);
            }
            else
            {
                ts = DateTime.Now.ToString("HH:mm:ss");
            }
            incoming.Enqueue(new LogEntry(ts, body, cat, color));
        }

        void FlushIncomingBatch()
        {
            var batch = new List<LogEntry>(64);
            while (batch.Count < FlushBatchLimit && incoming.TryDequeue(out var entry))
            {
                ring.Enqueue(entry);
                while (ring.Count > MaxLogLines) ring.Dequeue();
                if (MatchesFilter(entry)) batch.Add(entry);
            }

            if (batch.Count > 0)
                AppendBatchToRichBox(batch);

            UpdateCountLabel();
        }

        void AppendBatchToRichBox(List<LogEntry> batch)
        {
            if (logBox.IsDisposed || !logBox.IsHandleCreated) return;

            bool keepBottom = autoScrollCheck.Checked;
            var savedScroll = new POINT();
            int savedStart = logBox.SelectionStart;
            int savedLen = logBox.SelectionLength;
            if (!keepBottom) SendMessagePoint(logBox.Handle, EM_GETSCROLLPOS, IntPtr.Zero, ref savedScroll);

            SendMessageInt(logBox.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero);
            try
            {
                foreach (var e in batch)
                {
                    AppendFormattedEntry(e);
                    displayedLines++;
                }

                // Amortized trim so RichTextBox never grows past MaxLogLines
                if (displayedLines > MaxLogLines + 120)
                {
                    int excess = displayedLines - MaxLogLines;
                    int cutChar = logBox.GetFirstCharIndexFromLine(Math.Min(excess, Math.Max(0, logBox.Lines.Length - 1)));
                    if (cutChar > 0)
                    {
                        logBox.Select(0, cutChar);
                        logBox.ReadOnly = false;
                        logBox.SelectedText = "";
                        logBox.ReadOnly = true;
                        displayedLines = MaxLogLines;
                    }
                }

                if (keepBottom)
                {
                    ScrollToEnd();
                }
                else
                {
                    logBox.Select(Math.Min(savedStart, logBox.TextLength), savedLen);
                    SendMessagePoint(logBox.Handle, EM_SETSCROLLPOS, IntPtr.Zero, ref savedScroll);
                }
            }
            finally
            {
                SendMessageInt(logBox.Handle, WM_SETREDRAW, (IntPtr)1, IntPtr.Zero);
                logBox.Invalidate();
            }
        }

        void AppendFormattedEntry(LogEntry e)
        {
            logBox.SelectionStart = logBox.TextLength;
            logBox.SelectionLength = 0;
            logBox.SelectionColor = Theme.Muted;
            logBox.AppendText(e.Timestamp + "  ");
            logBox.SelectionColor = e.Color;
            logBox.AppendText(e.Text + Environment.NewLine);
        }

        void SetFilter(ConsoleCategory cat)
        {
            if (activeFilter == cat) return;
            activeFilter = cat;
            UpdateFilterStyles();
            RebuildVisibleLog();
        }

        void UpdateFilterStyles()
        {
            foreach (var kv in filterButtons)
            {
                bool active = kv.Key == activeFilter;
                var b = kv.Value;
                b.BackColor = active ? Theme.Accent : Theme.PanelHi;
                b.ForeColor = active ? Color.FromArgb(26, 20, 8) : Theme.Text;
                b.FlatAppearance.BorderColor = active ? Theme.AccentDim : Theme.Border;
            }
        }

        void RebuildVisibleLog()
        {
            if (logBox.IsDisposed || !logBox.IsHandleCreated) return;
            SendMessageInt(logBox.Handle, WM_SETREDRAW, IntPtr.Zero, IntPtr.Zero);
            try
            {
                logBox.Clear();
                displayedLines = 0;
                foreach (var e in ring)
                {
                    if (!MatchesFilter(e)) continue;
                    AppendFormattedEntry(e);
                    displayedLines++;
                }
                if (autoScrollCheck.Checked) ScrollToEnd();
            }
            finally
            {
                SendMessageInt(logBox.Handle, WM_SETREDRAW, (IntPtr)1, IntPtr.Zero);
                logBox.Invalidate();
            }
            UpdateCountLabel();
        }

        bool MatchesFilter(LogEntry e) => activeFilter == ConsoleCategory.All || e.Category == activeFilter;

        void UpdateCountLabel()
        {
            string text = activeFilter == ConsoleCategory.All
                ? $"{ring.Count} / {MaxLogLines}"
                : $"{displayedLines} shown ({ring.Count} / {MaxLogLines})";
            if (countLabel.Text != text) countLabel.Text = text;
        }

        void ScrollToEnd()
        {
            logBox.SelectionStart = logBox.TextLength;
            logBox.SelectionLength = 0;
            logBox.ScrollToCaret();
        }

        // ---- Line Classification ----
        static ConsoleCategory ClassifyLine(string line, out Color color)
        {
            string u = line.ToUpperInvariant();
            if (u.Contains("[ERR]") || u.Contains("ERROR") || u.Contains("EXCEPTION") || u.Contains("SCRIPT RUNTIME ERROR") || u.Contains("FAILED"))
            {
                color = Theme.Bad;
                return ConsoleCategory.Errors;
            }
            if (u.Contains("[WARN]") || u.Contains("WARNING"))
            {
                color = ColWarn;
                return ConsoleCategory.Errors;
            }
            if (u.Contains("[VOICE]"))
            {
                color = ColVoice;
                return ConsoleCategory.Voice;
            }
            if (u.Contains("[NET]") || u.Contains("[SYNC]") || u.Contains("HOSTING") || u.Contains("CONNECTED") || u.Contains("DISCONNECTED") || u.Contains("JOINED") || u.Contains("LEFT"))
            {
                color = ColNet;
                return ConsoleCategory.Net;
            }
            if (u.Contains("[GAME]") || u.Contains("[MOD]") || u.Contains("[AMP]"))
            {
                color = ColGame;
                return ConsoleCategory.Game;
            }
            if (u.Contains("[CMD]"))
            {
                color = Theme.Accent;
                return ConsoleCategory.All;
            }
            color = Theme.Text;
            return ConsoleCategory.All;
        }

        static Color ColorForCategory(ConsoleCategory cat, string line)
        {
            switch (cat)
            {
                case ConsoleCategory.Errors:
                    return line != null && line.IndexOf("[WARN]", StringComparison.OrdinalIgnoreCase) >= 0 ? ColWarn : Theme.Bad;
                case ConsoleCategory.Voice: return ColVoice;
                case ConsoleCategory.Net: return ColNet;
                case ConsoleCategory.Game: return ColGame;
                default: return Theme.Text;
            }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (HideOnUserClose && e.CloseReason == CloseReason.UserClosing)
            {
                e.Cancel = true;
                Hide();
                return;
            }
            flushTimer.Stop();
            base.OnFormClosing(e);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                flushTimer.Stop();
                flushTimer.Dispose();
            }
            base.Dispose(disposing);
        }

        // ---- Nested types & Win32 scroll/redraw helpers ----
        struct LogEntry
        {
            public readonly string Timestamp;
            public readonly string Text;
            public readonly ConsoleCategory Category;
            public readonly Color Color;

            public LogEntry(string ts, string text, ConsoleCategory cat, Color color)
            {
                Timestamp = ts;
                Text = text;
                Category = cat;
                Color = color;
            }
        }

        sealed class MicLevelBar : Control
        {
            float level;
            float vadThreshold = 0.015f;

            public float VadThreshold
            {
                get => vadThreshold;
                set
                {
                    if (Math.Abs(vadThreshold - value) > 0.001f)
                    {
                        vadThreshold = value;
                        Invalidate();
                    }
                }
            }

            public MicLevelBar()
            {
                SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer, true);
            }

            public void SetLevel(float v)
            {
                float clamped = v < 0f ? 0f : (v > 1f ? 1f : v);
                if (Math.Abs(level - clamped) < 0.015f && !(clamped == 0f && level > 0f)) return;
                level = clamped;
                Invalidate();
            }

            protected override void OnPaint(PaintEventArgs e)
            {
                var g = e.Graphics;
                g.Clear(Theme.Field);
                int w = Width - 2;
                int h = Height - 2;
                if (w > 0 && h > 0 && level > 0.005f)
                {
                    int fillW = (int)Math.Round(w * level);
                    Color barColor = level > 0.85f ? Theme.Bad : level > 0.6f ? Theme.Accent : Theme.Good;
                    using (var b = new SolidBrush(barColor))
                        g.FillRectangle(b, 1, 1, Math.Max(1, fillW), h);
                }

                // Draw subtle VAD threshold marker mapped with same visual curve as VoiceEngine
                float vadPos = (float)Math.Pow(Math.Min(1.0, vadThreshold * 4.0), 0.6);
                int vx = 1 + (int)Math.Round(Math.Max(0, w - 1) * Math.Min(1f, vadPos));
                using (var pen = new Pen(Theme.Muted))
                    g.DrawLine(pen, vx, 1, vx, Height - 2);

                using (var pen = new Pen(Theme.Border))
                    g.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
            }
        }

        const int WM_SETREDRAW = 0x000B;
        const int EM_GETSCROLLPOS = 0x04DD;
        const int EM_SETSCROLLPOS = 0x04DE;

        [StructLayout(LayoutKind.Sequential)]
        struct POINT { public int X, Y; }

        [DllImport("user32.dll", EntryPoint = "SendMessage")]
        static extern IntPtr SendMessageInt(IntPtr hWnd, int msg, IntPtr wParam, IntPtr lParam);

        [DllImport("user32.dll", EntryPoint = "SendMessage")]
        static extern IntPtr SendMessagePoint(IntPtr hWnd, int msg, IntPtr wParam, ref POINT lParam);
    }
}
