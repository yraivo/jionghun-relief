using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Text;
using System.Windows.Forms;

static class Launcher {
    const string Title = "囧魂";
    [STAThread]
    static int Main(string[] args) {
        Application.EnableVisualStyles();
        string root = AppDomain.CurrentDomain.BaseDirectory;
        string app = Path.Combine(root, "app");
        string log = Path.Combine(app, "launcher.log");
        string mode = Array.IndexOf(args, "--demo") >= 0 ? "demo" : "play";
        foreach (string check in new[] { "verify", "verify-opening", "verify-menu", "verify-battle", "verify-warp" })
            if (Array.IndexOf(args, "--" + check) >= 0) mode = check;
        bool checking = mode.StartsWith("verify", StringComparison.Ordinal);
        try {
            string game = null;
            string cache = Path.Combine(app, "cache");
            bool cached = File.Exists(Path.Combine(cache, ".ready"));
            // v0.1.0 did not retain failed WMA inputs. Healthy caches need no prompt.
            bool repair = cached && !Directory.Exists(Path.Combine(cache, ".wma"))
                && (!File.Exists(Path.Combine(cache, "Audio", "BGM", "ED-扭腰歌caramelldansen.wav"))
                    || !File.Exists(Path.Combine(cache, "Audio", "SE", "悉索声.wav")));
            if (!cached || repair) {
                foreach (string item in args) {
                    if (File.Exists(item) && Path.GetFileName(item).Equals("Game.rgssad", StringComparison.OrdinalIgnoreCase))
                        game = Path.GetDirectoryName(Path.GetFullPath(item));
                }
                if (game == null && File.Exists(Path.Combine(root, "Game.rgssad"))) game = root;
                var outer = Directory.GetParent(Path.GetDirectoryName(app));
                string parent = outer == null ? root : outer.FullName;
                if (game == null && File.Exists(Path.Combine(parent, "Game.rgssad"))) game = parent;
                if (game == null && checking) throw new IOException("未找到 Game.rgssad");
                if (game == null) {
                    using (var picker = new OpenFileDialog()) {
                        picker.Title = repair ? "补齐旧版缺失的音频，请重新选择 Game.rgssad" : "选择原版《囧魂》的 Game.rgssad";
                        picker.Filter = "Game.rgssad|Game.rgssad";
                        picker.RestoreDirectory = true;
                        if (picker.ShowDialog() == DialogResult.OK) game = Path.GetDirectoryName(picker.FileName);
                        else if (!cached) return 0;
                    }
                }
            }
            var start = new ProcessStartInfo(Path.Combine(app, "python", "python.exe"));
            start.WorkingDirectory = app;
            start.Arguments = "-B -X utf8 tools\\player.py \"" + Path.Combine(game ?? ".", ".") + "\" " + mode;
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.RedirectStandardOutput = true;
            start.RedirectStandardError = true;
            start.StandardOutputEncoding = Encoding.UTF8;
            start.StandardErrorEncoding = Encoding.UTF8;
            using (var window = new Form())
            using (var writer = new StreamWriter(log, false, new UTF8Encoding(false)))
            using (var player = new Process { StartInfo = start }) {
                window.Text = Title;
                window.FormBorderStyle = FormBorderStyle.FixedDialog;
                window.StartPosition = FormStartPosition.CenterScreen;
                window.ClientSize = new Size(310, 84);
                var phase = new Label { Left = 18, Top = 16, Width = 274, Height = 23, Text = "正在启动囧魂" };
                window.Controls.Add(phase);
                window.ControlBox = false;
                var progress = new ProgressBar { Left = 18, Top = 46, Width = 274, Height = 16, Style = ProgressBarStyle.Marquee };
                window.Controls.Add(progress);
                if (!checking) window.Show();
                string last = "", stage = "", notice = "";
                bool opened = false;
                writer.AutoFlush = true;
                DataReceivedEventHandler onLine = (o, e) => {
                    if (String.IsNullOrWhiteSpace(e.Data)) return;
                    lock (writer) {
                        writer.WriteLine(e.Data);
                        last = e.Data;
                        if (e.Data.StartsWith("进度 ")) stage = e.Data.Substring(3);
                        if (e.Data.StartsWith("提示 ")) notice = e.Data.Substring(3);
                        opened |= e.Data.Contains("connected through") || e.Data.Contains("已切换至经典窗口");
                    }
                };
                player.OutputDataReceived += onLine;
                player.ErrorDataReceived += onLine;
                player.Start();
                player.BeginOutputReadLine();
                player.BeginErrorReadLine();
                while (!player.WaitForExit(80)) {
                    Application.DoEvents();
                    bool connected;
                    string status, message;
                    lock (writer) { connected = opened; status = stage; message = notice; notice = ""; }
                    if (!checking && message != "")
                        MessageBox.Show(window, message, Title, MessageBoxButtons.OK, MessageBoxIcon.Information);
                    if (status != "" && phase.Text != status) {
                        phase.Text = status;
                        string[] counts = status.Substring(status.LastIndexOf(' ') + 1).Split('/');
                        int done, total;
                        if (counts.Length == 2 && Int32.TryParse(counts[0], out done) &&
                            Int32.TryParse(counts[1], out total) && done >= 0 && total >= done && total > 0) {
                            progress.Style = ProgressBarStyle.Continuous;
                            progress.Maximum = total;
                            progress.Value = done;
                        } else progress.Style = ProgressBarStyle.Marquee;
                    }
                    if (connected || checking) {
                        window.Hide();
                        break;
                    }
                }
                player.WaitForExit();
                window.Hide();
                if (player.ExitCode != 0 && !checking)
                    MessageBox.Show(last + "\n\n" + log, Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
                return player.ExitCode;
            }
        } catch (IOException e) {
            if (!checking) MessageBox.Show("无法访问启动文件，请确认没有重复启动，并检查目录权限。\n" + e.Message,
                                          Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        } catch (Exception e) {
            if (!checking) MessageBox.Show(e.Message, Title, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }
}
