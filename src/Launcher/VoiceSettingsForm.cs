using System;
using System.Collections.Generic;
using System.Drawing;
using System.Windows.Forms;

namespace AlyxMP
{
    /// <summary>Compact dark settings dialog for VR/desktop audio routing, PTT key, VAD, mic gain, and Opus bitrate.</summary>
    sealed class VoiceSettingsForm : Form
    {
        static readonly (int vk, string label)[] PttKeys =
        {
            (0x56, "V"),
            (0x42, "B"),
            (0x47, "G"),
            (0x54, "T"),
            (0x46, "F"),
            (0x14, "CapsLock"),
            (0xA4, "Left Alt"),
            (0x20, "Space"),
            (0x05, "Mouse 4"),
            (0x06, "Mouse 5"),
        };

        static readonly int[] Bitrates = { 16000, 28000, 48000 };

        readonly Settings settings;
        readonly ComboBox outCombo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, BackColor = Theme.Field, ForeColor = Theme.Text, FlatStyle = FlatStyle.Flat, Font = Theme.Ui };
        readonly ComboBox pttCombo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, BackColor = Theme.Field, ForeColor = Theme.Text, FlatStyle = FlatStyle.Flat, Font = Theme.Ui };
        readonly NumericUpDown vadInput = new NumericUpDown { Minimum = 2, Maximum = 250, Increment = 2, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, Font = Theme.Ui };
        readonly NumericUpDown gainInput = new NumericUpDown { Minimum = 20, Maximum = 400, Increment = 10, BackColor = Theme.Field, ForeColor = Theme.Text, BorderStyle = BorderStyle.FixedSingle, Font = Theme.Ui };
        readonly ComboBox bitrateCombo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, BackColor = Theme.Field, ForeColor = Theme.Text, FlatStyle = FlatStyle.Flat, Font = Theme.Ui };
        readonly CheckBox radioCheck = Theme.Check("Radio mode (ignore 3D distance fade)");
        readonly Button okBtn = Theme.Button("OK", true);
        readonly Button cancelBtn = Theme.Button("Cancel");

        public static string PttKeyLabel(int vk)
        {
            foreach (var k in PttKeys) if (k.vk == vk) return k.label;
            return "0x" + vk.ToString("X");
        }

        public static string PttShortLabel(int vk)
        {
            switch (vk)
            {
                case 0x14: return "Caps";
                case 0xA4: return "Alt";
                case 0x20: return "Spc";
                case 0x05: return "M4";
                case 0x06: return "M5";
                default: return PttKeyLabel(vk);
            }
        }

        public VoiceSettingsForm(Settings settings)
        {
            this.settings = settings;
            Text = "Voice Settings";
            Theme.Apply(this);
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;
            MinimizeBox = false;
            StartPosition = FormStartPosition.CenterParent;
            ShowInTaskbar = false;

            BuildLayout();
            Theme.ScaleLayout(this, new Size(446, 272));
            LoadValues();
        }

        void BuildLayout()
        {
            int y = 16;
            void Row(string text, Control ctl, int w)
            {
                var lbl = Theme.Label(text);
                lbl.Location = new Point(18, y + 3);
                ctl.SetBounds(152, y, w, 24);
                Controls.AddRange(new Control[] { lbl, ctl });
                y += 32;
            }

            Row("Output device", outCombo, 274);
            Row("Push-to-talk key", pttCombo, 140);
            Row("Mic threshold (VAD)", vadInput, 80);
            Row("Mic gain (%)", gainInput, 80);
            Row("Opus bitrate", bitrateCombo, 140);

            var vadHint = Theme.Label("Lower = more sensitive (def 15)", Theme.Ui, Theme.Muted);
            vadHint.Location = new Point(240, 83);
            Controls.Add(vadHint);

            radioCheck.Location = new Point(18, y + 2);
            Controls.Add(radioCheck);
            y += 36;

            okBtn.SetBounds(250, y, 84, 30);
            cancelBtn.SetBounds(342, y, 84, 30);
            okBtn.Click += (s, e) => { SaveValues(); DialogResult = DialogResult.OK; Close(); };
            cancelBtn.Click += (s, e) => { DialogResult = DialogResult.Cancel; Close(); };
            AcceptButton = okBtn;
            CancelButton = cancelBtn;
            Controls.AddRange(new Control[] { okBtn, cancelBtn });
        }

        void LoadValues()
        {
            outCombo.Items.Clear();
            outCombo.Items.Add("Default output");
            var outDevs = VoiceEngine.GetOutputDevices();
            foreach (var d in outDevs) outCombo.Items.Add(d);
            int oi = VoiceEngine.ResolveDeviceIndex(outDevs, settings.VoiceOutputDevice, settings.VoiceOutputName) + 1;
            outCombo.SelectedIndex = (oi >= 0 && oi < outCombo.Items.Count) ? oi : 0;

            pttCombo.Items.Clear();
            int pttSel = 0;
            for (int i = 0; i < PttKeys.Length; i++)
            {
                pttCombo.Items.Add(PttKeys[i].label);
                if (PttKeys[i].vk == settings.VoicePttKey) pttSel = i;
            }
            pttCombo.SelectedIndex = pttSel;

            vadInput.Value = Math.Max(2, Math.Min(250, settings.VoiceVad));
            gainInput.Value = Math.Max(20, Math.Min(400, settings.VoiceMicGain));

            bitrateCombo.Items.Clear();
            int brSel = 1;
            for (int i = 0; i < Bitrates.Length; i++)
            {
                bitrateCombo.Items.Add((Bitrates[i] / 1000) + " kbps");
                if (settings.VoiceBitrate <= Bitrates[i] && i == 0) brSel = 0;
                else if (Math.Abs(settings.VoiceBitrate - Bitrates[i]) < 4000) brSel = i;
            }
            bitrateCombo.SelectedIndex = brSel;
            radioCheck.Checked = settings.VoiceRadio;
        }

        void SaveValues()
        {
            settings.VoiceOutputDevice = outCombo.SelectedIndex - 1;
            settings.VoiceOutputName = outCombo.SelectedIndex > 0 ? (outCombo.SelectedItem as string ?? "") : "";
            if (pttCombo.SelectedIndex >= 0 && pttCombo.SelectedIndex < PttKeys.Length)
                settings.VoicePttKey = PttKeys[pttCombo.SelectedIndex].vk;
            settings.VoiceVad = (int)vadInput.Value;
            settings.VoiceMicGain = (int)gainInput.Value;
            if (bitrateCombo.SelectedIndex >= 0 && bitrateCombo.SelectedIndex < Bitrates.Length)
                settings.VoiceBitrate = Bitrates[bitrateCombo.SelectedIndex];
            settings.VoiceRadio = radioCheck.Checked;
            settings.Save();
        }
    }
}
