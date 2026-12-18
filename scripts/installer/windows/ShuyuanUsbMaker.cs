// Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
// SPDX-License-Identifier: Apache-2.0
// 枢元 OS 安装 U 盘制作工具（Windows WinForms，.NET Framework 4.x，C# 5）
// 功能：校验 raw GPT 镜像（SHA-256 + GPT + p1 EF00），枚举 USB 整盘，DD 模式写入并可选读回校验。
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Management;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Security.Principal;
using System.Text;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32.SafeHandles;

[assembly: System.Reflection.AssemblyTitle("枢元 OS 安装 U 盘制作工具")]
[assembly: System.Reflection.AssemblyDescription("Shuyuan AgentOS Install USB Maker (Windows DD writer)")]
[assembly: System.Reflection.AssemblyCompany("Shuyuan AgentOS")]
[assembly: System.Reflection.AssemblyProduct("Shuyuan AgentOS Installer")]
[assembly: System.Reflection.AssemblyVersion("1.0.0.0")]
[assembly: System.Reflection.AssemblyFileVersion("1.0.0.0")]

namespace ShuyuanUsbMaker
{
    internal sealed class ImageInfo
    {
        public string Path;
        public long Size;
        public string Sha256;
        public bool HasSidecar;
    }

    internal sealed class DiskInfo
    {
        public int Index;
        public string Model;
        public long Size;
        public string InterfaceType;

        public override string ToString()
        {
            return string.Format("PhysicalDrive{0} | {1} | {2:F2} GiB | {3}",
                Index, Model, Size / 1073741824.0, InterfaceType);
        }
    }

    internal sealed class WriteJob
    {
        public string ImagePath;
        public long ImageSize;
        public string ExpectedSha256;
        public int DiskIndex;
        public bool VerifyAfter;
        public BackgroundWorker Worker;
    }

    internal static class NativeMethods
    {
        public const uint GENERIC_READ = 0x80000000;
        public const uint GENERIC_WRITE = 0x40000000;
        public const uint FILE_SHARE_READ = 0x00000001;
        public const uint FILE_SHARE_WRITE = 0x00000002;
        public const uint OPEN_EXISTING = 3;
        public const uint FSCTL_LOCK_VOLUME = 0x00090018;
        public const uint FSCTL_DISMOUNT_VOLUME = 0x00090020;
        public static readonly IntPtr INVALID_HANDLE_VALUE = new IntPtr(-1);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern IntPtr CreateFileW(string lpFileName, uint dwDesiredAccess, uint dwShareMode,
            IntPtr lpSecurityAttributes, uint dwCreationDisposition, uint dwFlagsAndAttributes,
            IntPtr hTemplateFile);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool DeviceIoControl(IntPtr hDevice, uint dwIoControlCode,
            IntPtr lpInBuffer, uint nInBufferSize, IntPtr lpOutBuffer, uint nOutBufferSize,
            out uint lpBytesReturned, IntPtr lpOverlapped);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool CloseHandle(IntPtr hObject);

        public static int LastError()
        {
            return Marshal.GetLastWin32Error();
        }
    }

    internal static class ImageValidator
    {
        private static readonly byte[] EspTypeGuid = new byte[]
        {
            0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
            0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B
        };

        public static ImageInfo Validate(string path, out string error)
        {
            error = null;
            try
            {
                if (string.IsNullOrWhiteSpace(path) || !File.Exists(path))
                {
                    error = "镜像文件不存在: " + path;
                    return null;
                }
                FileInfo fi = new FileInfo(path);
                if (fi.Length < 4096)
                {
                    error = "镜像文件过小，不像 raw 磁盘镜像";
                    return null;
                }

                string expected = null;
                bool hasSidecar = false;
                string shaPath = path + ".sha256";
                if (File.Exists(shaPath))
                {
                    string[] lines = File.ReadAllLines(shaPath);
                    if (lines.Length == 0)
                    {
                        error = "校验文件为空: " + shaPath;
                        return null;
                    }
                    string[] parts = lines[0].Trim().Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
                    if (parts.Length == 0 || !IsHex64(parts[0]))
                    {
                        error = "校验文件格式无效（首字段必须是 64 位十六进制 SHA-256）: " + shaPath;
                        return null;
                    }
                    expected = parts[0].ToLowerInvariant();
                    hasSidecar = true;
                }

                string actual = ComputeSha256(path);
                if (expected != null && !string.Equals(expected, actual, StringComparison.OrdinalIgnoreCase))
                {
                    error = "镜像 SHA-256 与 .sha256 不一致\r\n期望: " + expected + "\r\n实际: " + actual;
                    return null;
                }

                using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read))
                {
                    byte[] mbr = new byte[512];
                    fs.Seek(0, SeekOrigin.Begin);
                    ReadFull(fs, mbr, 512);
                    if (mbr[510] != 0x55 || mbr[511] != 0xAA)
                    {
                        error = "镜像缺少 MBR 55AA 签名";
                        return null;
                    }
                    byte[] hdr = new byte[512];
                    fs.Seek(512, SeekOrigin.Begin);
                    ReadFull(fs, hdr, 512);
                    if (Encoding.ASCII.GetString(hdr, 0, 8) != "EFI PART")
                    {
                        error = "镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）";
                        return null;
                    }
                    ulong entriesLba = BitConverter.ToUInt64(hdr, 72);
                    uint numEntries = BitConverter.ToUInt32(hdr, 80);
                    uint entrySize = BitConverter.ToUInt32(hdr, 84);
                    if (numEntries < 1 || entrySize < 128 || entriesLba == 0 || entriesLba > (ulong)(fi.Length / 512))
                    {
                        error = "镜像 GPT 头字段异常";
                        return null;
                    }
                    byte[] entry = new byte[128];
                    fs.Seek((long)(entriesLba * 512UL), SeekOrigin.Begin);
                    ReadFull(fs, entry, 128);
                    for (int i = 0; i < 16; i++)
                    {
                        if (entry[i] != EspTypeGuid[i])
                        {
                            error = "镜像 p1 不是 EFI System (EF00) 分区";
                            return null;
                        }
                    }
                }

                ImageInfo info = new ImageInfo();
                info.Path = Path.GetFullPath(path);
                info.Size = fi.Length;
                info.Sha256 = actual;
                info.HasSidecar = hasSidecar;
                return info;
            }
            catch (Exception ex)
            {
                error = "校验镜像失败: " + ex.Message;
                return null;
            }
        }

        private static bool IsHex64(string s)
        {
            if (s == null || s.Length != 64) return false;
            for (int i = 0; i < s.Length; i++)
            {
                char c = s[i];
                bool ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
                if (!ok) return false;
            }
            return true;
        }

        private static void ReadFull(Stream s, byte[] buf, int count)
        {
            int done = 0;
            while (done < count)
            {
                int n = s.Read(buf, done, count - done);
                if (n <= 0) throw new IOException("读取镜像时提前结束");
                done += n;
            }
        }

        public static string ComputeSha256(string path)
        {
            using (FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1048576, FileOptions.SequentialScan))
            using (SHA256 sha = SHA256.Create())
            {
                byte[] buf = new byte[1048576];
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0)
                {
                    sha.TransformBlock(buf, 0, n, null, 0);
                }
                sha.TransformFinalBlock(new byte[0], 0, 0);
                return ToHex(sha.Hash);
            }
        }

        public static string ToHex(byte[] data)
        {
            StringBuilder sb = new StringBuilder(data.Length * 2);
            for (int i = 0; i < data.Length; i++) sb.Append(data[i].ToString("x2"));
            return sb.ToString();
        }
    }

    internal static class DiskEnumerator
    {
        public static int GetSystemDiskIndex()
        {
            try
            {
                string sysRoot = Path.GetPathRoot(Environment.SystemDirectory);
                if (string.IsNullOrEmpty(sysRoot)) return -1;
                string drive = sysRoot.TrimEnd('\\');
                string query = string.Format(
                    "ASSOCIATORS OF {{Win32_LogicalDisk.DeviceID='{0}'}} WHERE AssocClass=Win32_LogicalDiskToPartition",
                    drive);
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(query))
                {
                    foreach (ManagementObject mo in searcher.Get())
                    {
                        object v = mo["DiskIndex"];
                        if (v != null) return Convert.ToInt32(v);
                    }
                }
            }
            catch
            {
            }
            return -1;
        }

        public static List<DiskInfo> GetUsbDisks()
        {
            int systemDisk = GetSystemDiskIndex();
            List<DiskInfo> list = new List<DiskInfo>();
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT Index, Model, Size, InterfaceType FROM Win32_DiskDrive"))
                {
                    foreach (ManagementObject mo in searcher.Get())
                    {
                        string iface = Convert.ToString(mo["InterfaceType"]);
                        if (!string.Equals(iface, "USB", StringComparison.OrdinalIgnoreCase)) continue;
                        int idx = Convert.ToInt32(mo["Index"]);
                        if (idx == systemDisk) continue;
                        long size = 0;
                        object sz = mo["Size"];
                        if (sz != null) long.TryParse(sz.ToString(), out size);
                        DiskInfo d = new DiskInfo();
                        d.Index = idx;
                        d.Model = Convert.ToString(mo["Model"]).Trim();
                        d.Size = size;
                        d.InterfaceType = iface;
                        list.Add(d);
                    }
                }
            }
            catch
            {
            }
            list.Sort(delegate(DiskInfo a, DiskInfo b) { return a.Index.CompareTo(b.Index); });
            return list;
        }

        public static List<string> GetDriveLettersForDisk(int diskIndex)
        {
            List<string> letters = new List<string>();
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT * FROM Win32_DiskPartition WHERE DiskIndex=" + diskIndex))
                {
                    foreach (ManagementObject part in searcher.Get())
                    {
                        foreach (ManagementObject ld in part.GetRelated("Win32_LogicalDisk"))
                        {
                            string id = Convert.ToString(ld["DeviceID"]);
                            if (!string.IsNullOrEmpty(id)) letters.Add(id);
                        }
                    }
                }
            }
            catch
            {
            }
            return letters;
        }
    }

    internal static class UsbWriter
    {
        private const long MinDiskBytes = 4L * 1024L * 1024L * 1024L;

        public static void Write(WriteJob job)
        {
            if (job.ImageSize <= 0) throw new InvalidOperationException("镜像大小无效");
            if (job.ImageSize > MinDiskBytes * 1024L) throw new InvalidOperationException("镜像大小超出支持范围");

            List<IntPtr> volumeLocks = new List<IntPtr>();
            try
            {
                List<string> letters = DiskEnumerator.GetDriveLettersForDisk(job.DiskIndex);
                foreach (string letter in letters)
                {
                    IntPtr vh = NativeMethods.CreateFileW(@"\\.\" + letter,
                        NativeMethods.GENERIC_READ | NativeMethods.GENERIC_WRITE,
                        NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE,
                        IntPtr.Zero, NativeMethods.OPEN_EXISTING, 0, IntPtr.Zero);
                    if (vh == NativeMethods.INVALID_HANDLE_VALUE) continue;
                    uint ret;
                    NativeMethods.DeviceIoControl(vh, NativeMethods.FSCTL_LOCK_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out ret, IntPtr.Zero);
                    NativeMethods.DeviceIoControl(vh, NativeMethods.FSCTL_DISMOUNT_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out ret, IntPtr.Zero);
                    volumeLocks.Add(vh);
                }

                string devPath = @"\\.\PhysicalDrive" + job.DiskIndex;
                IntPtr h = NativeMethods.CreateFileW(devPath,
                    NativeMethods.GENERIC_READ | NativeMethods.GENERIC_WRITE,
                    NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE,
                    IntPtr.Zero, NativeMethods.OPEN_EXISTING, 0, IntPtr.Zero);
                if (h == NativeMethods.INVALID_HANDLE_VALUE)
                    throw new IOException("无法打开 " + devPath + "（错误 " + NativeMethods.LastError() + "）。请确认以管理员身份运行，且目标盘未被占用。");

                using (SafeFileHandle safe = new SafeFileHandle(h, true))
                using (FileStream dst = new FileStream(safe, FileAccess.ReadWrite, 1048576, false))
                using (FileStream src = new FileStream(job.ImagePath, FileMode.Open, FileAccess.Read, FileShare.Read, 1048576, FileOptions.SequentialScan))
                {
                    byte[] buf = new byte[1048576];
                    long done = 0;
                    int n;
                    while ((n = src.Read(buf, 0, buf.Length)) > 0)
                    {
                        dst.Write(buf, 0, n);
                        done += n;
                        if (job.Worker != null)
                        {
                            int pct = (int)(done * 100 / job.ImageSize);
                            job.Worker.ReportProgress(Math.Min(100, pct),
                                string.Format("正在写入: {0:F1} / {1:F1} MiB", done / 1048576.0, job.ImageSize / 1048576.0));
                        }
                    }
                    dst.Flush(true);
                }

                if (job.VerifyAfter)
                {
                    IntPtr hr = NativeMethods.CreateFileW(devPath, NativeMethods.GENERIC_READ,
                        NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE,
                        IntPtr.Zero, NativeMethods.OPEN_EXISTING, 0, IntPtr.Zero);
                    if (hr == NativeMethods.INVALID_HANDLE_VALUE)
                        throw new IOException("读回校验时无法打开 " + devPath + "（错误 " + NativeMethods.LastError() + "）");
                    using (SafeFileHandle safeRead = new SafeFileHandle(hr, true))
                    using (FileStream rd = new FileStream(safeRead, FileAccess.Read, 1048576, false))
                    using (SHA256 sha = SHA256.Create())
                    {
                        byte[] buf = new byte[1048576];
                        long done = 0;
                        while (done < job.ImageSize)
                        {
                            int want = (int)Math.Min((long)buf.Length, job.ImageSize - done);
                            int n = rd.Read(buf, 0, want);
                            if (n <= 0) throw new IOException("读回校验时提前到达设备末尾");
                            sha.TransformBlock(buf, 0, n, null, 0);
                            done += n;
                            if (job.Worker != null)
                            {
                                int pct = (int)(done * 100 / job.ImageSize);
                                job.Worker.ReportProgress(100 + Math.Min(100, pct),
                                    string.Format("正在读回校验: {0:F1} / {1:F1} MiB", done / 1048576.0, job.ImageSize / 1048576.0));
                            }
                        }
                        sha.TransformFinalBlock(new byte[0], 0, 0);
                        string got = ImageValidator.ToHex(sha.Hash);
                        if (!string.Equals(got, job.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                            throw new InvalidOperationException("读回 SHA-256 不一致\r\n期望: " + job.ExpectedSha256 + "\r\n实际: " + got);
                    }
                }
                if (job.Worker != null) job.Worker.ReportProgress(200, "写入完成");
            }
            finally
            {
                foreach (IntPtr vh in volumeLocks)
                {
                    if (vh != NativeMethods.INVALID_HANDLE_VALUE) NativeMethods.CloseHandle(vh);
                }
            }
        }
    }

    internal sealed class MainForm : Form
    {
        private readonly string initialImage;
        private TextBox txtImage;
        private Button btnBrowse;
        private Button btnValidate;
        private Label lblImageInfo;
        private ComboBox cmbDisk;
        private Button btnRefresh;
        private Label lblDiskInfo;
        private TextBox txtConfirm;
        private CheckBox chkVerify;
        private Button btnWrite;
        private Label lblProgress;
        private ProgressBar pb;
        private BackgroundWorker validateWorker;
        private BackgroundWorker writeWorker;
        private ImageInfo imageInfo;
        private List<DiskInfo> disks;
        private bool busy;

        public MainForm(string initialImagePath)
        {
            initialImage = initialImagePath;
            InitializeComponent();
            this.Load += OnFormLoad;
        }

        private void InitializeComponent()
        {
            this.Text = "枢元 OS 安装 U 盘制作工具";
            this.ClientSize = new Size(760, 560);
            this.FormBorderStyle = FormBorderStyle.FixedSingle;
            this.MaximizeBox = false;
            this.StartPosition = FormStartPosition.CenterScreen;
            this.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Regular, GraphicsUnit.Point);
            this.AutoScaleMode = AutoScaleMode.Font;

            Label title = new Label();
            title.Text = "枢元 OS 安装 U 盘制作工具（GPT + UEFI / raw DD）";
            title.Font = new Font("Microsoft YaHei UI", 12F, FontStyle.Bold, GraphicsUnit.Point);
            title.SetBounds(16, 12, 720, 28);
            this.Controls.Add(title);

            Label intro = new Label();
            intro.Text = "将预构建的 shuyuan-install-usb.img 原样写入整块 U 盘。未签名镜像，3A6000 需关闭 Secure Boot 与 CSM。";
            intro.ForeColor = Color.DimGray;
            intro.SetBounds(16, 42, 720, 22);
            this.Controls.Add(intro);

            GroupBox gbImage = new GroupBox();
            gbImage.Text = "1. 选择并校验安装镜像";
            gbImage.SetBounds(16, 72, 728, 132);
            this.Controls.Add(gbImage);

            txtImage = new TextBox();
            txtImage.SetBounds(12, 28, 600, 24);
            txtImage.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            txtImage.TextChanged += OnImageTextChanged;
            gbImage.Controls.Add(txtImage);

            btnBrowse = new Button();
            btnBrowse.Text = "浏览...";
            btnBrowse.SetBounds(620, 27, 96, 26);
            btnBrowse.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            btnBrowse.Click += OnBrowseClick;
            gbImage.Controls.Add(btnBrowse);

            btnValidate = new Button();
            btnValidate.Text = "校验镜像";
            btnValidate.SetBounds(12, 62, 96, 28);
            btnValidate.Click += OnValidateClick;
            gbImage.Controls.Add(btnValidate);

            lblImageInfo = new Label();
            lblImageInfo.Text = "尚未校验镜像。校验项：SHA-256（若有 .sha256）、MBR/GPT 签名、p1 EFI System 分区。";
            lblImageInfo.SetBounds(120, 60, 596, 58);
            lblImageInfo.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            lblImageInfo.ForeColor = Color.DimGray;
            gbImage.Controls.Add(lblImageInfo);

            GroupBox gbDisk = new GroupBox();
            gbDisk.Text = "2. 选择目标 U 盘（仅列出 USB 磁盘，系统盘已排除）";
            gbDisk.SetBounds(16, 214, 728, 154);
            this.Controls.Add(gbDisk);

            cmbDisk = new ComboBox();
            cmbDisk.DropDownStyle = ComboBoxStyle.DropDownList;
            cmbDisk.SetBounds(12, 28, 600, 24);
            cmbDisk.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            cmbDisk.SelectedIndexChanged += OnDiskSelectionChanged;
            gbDisk.Controls.Add(cmbDisk);

            btnRefresh = new Button();
            btnRefresh.Text = "刷新列表";
            btnRefresh.SetBounds(620, 27, 96, 26);
            btnRefresh.Anchor = AnchorStyles.Top | AnchorStyles.Right;
            btnRefresh.Click += OnRefreshClick;
            gbDisk.Controls.Add(btnRefresh);

            lblDiskInfo = new Label();
            lblDiskInfo.Text = "请选择 USB 整盘。";
            lblDiskInfo.SetBounds(12, 62, 704, 44);
            lblDiskInfo.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            gbDisk.Controls.Add(lblDiskInfo);

            Label lblWarn = new Label();
            lblWarn.Text = "警告：写入会彻底清空整块 U 盘（包括所有分区与数据）；请确认不是系统盘或数据备份盘。";
            lblWarn.ForeColor = Color.Firebrick;
            lblWarn.SetBounds(12, 112, 704, 24);
            lblWarn.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            gbDisk.Controls.Add(lblWarn);

            GroupBox gbWrite = new GroupBox();
            gbWrite.Text = "3. 确认并写入";
            gbWrite.SetBounds(16, 378, 728, 166);
            this.Controls.Add(gbWrite);

            Label lblConfirm = new Label();
            lblConfirm.Text = "输入 INSTALL 解锁写入：";
            lblConfirm.SetBounds(12, 30, 160, 24);
            gbWrite.Controls.Add(lblConfirm);

            txtConfirm = new TextBox();
            txtConfirm.SetBounds(176, 28, 160, 24);
            txtConfirm.TextChanged += OnConfirmChanged;
            gbWrite.Controls.Add(txtConfirm);

            chkVerify = new CheckBox();
            chkVerify.Text = "写入后读回校验 SHA-256（较慢，推荐）";
            chkVerify.SetBounds(352, 27, 300, 24);
            chkVerify.Checked = true;
            gbWrite.Controls.Add(chkVerify);

            btnWrite = new Button();
            btnWrite.Text = "开始写入 U 盘";
            btnWrite.SetBounds(12, 66, 160, 34);
            btnWrite.Enabled = false;
            btnWrite.Click += OnWriteClick;
            gbWrite.Controls.Add(btnWrite);

            lblProgress = new Label();
            lblProgress.Text = "就绪。";
            lblProgress.SetBounds(184, 68, 528, 30);
            lblProgress.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            gbWrite.Controls.Add(lblProgress);

            pb = new ProgressBar();
            pb.SetBounds(12, 112, 700, 22);
            pb.Minimum = 0;
            pb.Maximum = 200;
            pb.Value = 0;
            pb.Anchor = AnchorStyles.Top | AnchorStyles.Left | AnchorStyles.Right;
            gbWrite.Controls.Add(pb);

            Label lblFoot = new Label();
            lblFoot.Text = "写完后请安全弹出并重新插拔 U 盘；在 3A6000 启动菜单选择带 UEFI: 前缀的 U 盘。";
            lblFoot.ForeColor = Color.DimGray;
            lblFoot.SetBounds(16, 552, 728, 20);
            this.Controls.Add(lblFoot);
            this.ClientSize = new Size(760, 580);

            validateWorker = new BackgroundWorker();
            validateWorker.WorkerReportsProgress = false;
            validateWorker.DoWork += ValidateWorkerDoWork;
            validateWorker.RunWorkerCompleted += ValidateWorkerCompleted;

            writeWorker = new BackgroundWorker();
            writeWorker.WorkerReportsProgress = true;
            writeWorker.DoWork += WriteWorkerDoWork;
            writeWorker.ProgressChanged += WriteWorkerProgress;
            writeWorker.RunWorkerCompleted += WriteWorkerCompleted;
        }

        private void OnFormLoad(object sender, EventArgs e)
        {
            string img = initialImage;
            if (string.IsNullOrEmpty(img))
            {
                string baseDir = AppDomain.CurrentDomain.BaseDirectory;
                string[] candidates = new string[]
                {
                    Path.Combine(baseDir, "shuyuan-install-usb.img"),
                    Path.GetFullPath(Path.Combine(baseDir, @"..\shuyuan-install-usb.img")),
                    Path.GetFullPath(Path.Combine(baseDir, @"..\..\shuyuan-install-usb.img"))
                };
                foreach (string c in candidates)
                {
                    if (File.Exists(c)) { img = c; break; }
                }
            }
            if (!string.IsNullOrEmpty(img)) txtImage.Text = img;
            RefreshDisks();
        }

        private void OnImageTextChanged(object sender, EventArgs e)
        {
            imageInfo = null;
            lblImageInfo.ForeColor = Color.DimGray;
            lblImageInfo.Text = "镜像已改变，请点击“校验镜像”。";
            UpdateWriteEnabled();
        }

        private void OnBrowseClick(object sender, EventArgs e)
        {
            using (OpenFileDialog dlg = new OpenFileDialog())
            {
                dlg.Title = "选择枢元 OS 安装 U 盘镜像";
                dlg.Filter = "raw 镜像 (*.img)|*.img|所有文件 (*.*)|*.*";
                if (txtImage.TextLength > 0)
                {
                    try { dlg.InitialDirectory = Path.GetDirectoryName(txtImage.Text); } catch { }
                }
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    txtImage.Text = dlg.FileName;
                }
            }
        }

        private void OnValidateClick(object sender, EventArgs e)
        {
            if (busy || validateWorker.IsBusy) return;
            string path = txtImage.Text.Trim();
            if (path.Length == 0)
            {
                MessageBox.Show(this, "请先选择镜像文件。", "提示", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }
            validateWorker.RunWorkerAsync(path);
            btnValidate.Enabled = false;
            lblImageInfo.ForeColor = Color.DimGray;
            lblImageInfo.Text = "正在校验镜像（计算 SHA-256）...";
        }

        private void ValidateWorkerDoWork(object sender, DoWorkEventArgs e)
        {
            string path = (string)e.Argument;
            string err;
            ImageInfo info = ImageValidator.Validate(path, out err);
            e.Result = new object[] { path, info, err };
        }

        private void ValidateWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            btnValidate.Enabled = true;
            if (e.Error != null)
            {
                lblImageInfo.ForeColor = Color.Firebrick;
                lblImageInfo.Text = "校验异常: " + e.Error.Message;
                imageInfo = null;
                UpdateWriteEnabled();
                return;
            }
            object[] arr = (object[])e.Result;
            string path = (string)arr[0];
            ImageInfo info = (ImageInfo)arr[1];
            string err = (string)arr[2];
            if (info == null)
            {
                imageInfo = null;
                lblImageInfo.ForeColor = Color.Firebrick;
                lblImageInfo.Text = "校验失败: " + err;
            }
            else if (!string.Equals(path, txtImage.Text.Trim(), StringComparison.OrdinalIgnoreCase) &&
                     !string.Equals(info.Path, txtImage.Text.Trim(), StringComparison.OrdinalIgnoreCase))
            {
                imageInfo = null;
                lblImageInfo.ForeColor = Color.Firebrick;
                lblImageInfo.Text = "镜像路径已变化，请重新校验。";
            }
            else
            {
                imageInfo = info;
                lblImageInfo.ForeColor = Color.DarkGreen;
                lblImageInfo.Text = string.Format("校验通过: {0} bytes | SHA-256 {1}{2}\r\nGPT 有效，p1 = EFI System (EF00)",
                    info.Size, info.Sha256, info.HasSidecar ? "（已匹配 .sha256）" : "（无旁路 .sha256）");
            }
            UpdateWriteEnabled();
        }

        private void OnRefreshClick(object sender, EventArgs e)
        {
            RefreshDisks();
        }

        private void RefreshDisks()
        {
            disks = DiskEnumerator.GetUsbDisks();
            cmbDisk.Items.Clear();
            foreach (DiskInfo d in disks) cmbDisk.Items.Add(d);
            if (cmbDisk.Items.Count > 0)
            {
                cmbDisk.SelectedIndex = 0;
            }
            else
            {
                lblDiskInfo.Text = "未发现 USB 磁盘。请插入 U 盘后点击“刷新列表”。";
            }
            UpdateWriteEnabled();
        }

        private void OnDiskSelectionChanged(object sender, EventArgs e)
        {
            UpdateDiskInfo();
            UpdateWriteEnabled();
        }

        private void UpdateDiskInfo()
        {
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            if (d == null)
            {
                if (cmbDisk.Items.Count == 0)
                    lblDiskInfo.Text = "未发现 USB 磁盘。请插入 U 盘后点击“刷新列表”。";
                else
                    lblDiskInfo.Text = "请选择 USB 整盘。";
                return;
            }
            string extra = "";
            if (imageInfo != null)
            {
                if (d.Size < imageInfo.Size) extra = " | 容量小于镜像，不能写入";
                else if (d.Size < 4L * 1024L * 1024L * 1024L) extra = " | 小于 4 GiB，不建议作为安装盘";
                else extra = string.Format(" | 可写入（镜像 {0:F2} GiB）", imageInfo.Size / 1073741824.0);
            }
            lblDiskInfo.Text = string.Format("已选: PhysicalDrive{0} | {1} | {2:F2} GiB{3}",
                d.Index, d.Model, d.Size / 1073741824.0, extra);
        }

        private void OnConfirmChanged(object sender, EventArgs e)
        {
            UpdateWriteEnabled();
        }

        private void UpdateWriteEnabled()
        {
            bool ok = !busy && imageInfo != null && disks != null &&
                      string.Equals(txtImage.Text.Trim(), imageInfo.Path, StringComparison.OrdinalIgnoreCase) &&
                      txtConfirm.Text == "INSTALL";
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            if (ok)
            {
                if (d == null) ok = false;
                else if (d.Size < imageInfo.Size || d.Size < 4L * 1024L * 1024L * 1024L) ok = false;
            }
            btnWrite.Enabled = ok;
            btnBrowse.Enabled = !busy;
            btnValidate.Enabled = !busy && !validateWorker.IsBusy;
            btnRefresh.Enabled = !busy;
            cmbDisk.Enabled = !busy;
            txtConfirm.Enabled = !busy;
            chkVerify.Enabled = !busy;
        }

        private static bool IsAdministrator()
        {
            try
            {
                WindowsIdentity id = WindowsIdentity.GetCurrent();
                WindowsPrincipal p = new WindowsPrincipal(id);
                return p.IsInRole(WindowsBuiltInRole.Administrator);
            }
            catch
            {
                return false;
            }
        }

        private void OnWriteClick(object sender, EventArgs e)
        {
            if (busy) return;
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            if (imageInfo == null || d == null || txtConfirm.Text != "INSTALL") return;

            if (!IsAdministrator())
            {
                DialogResult r = MessageBox.Show(this,
                    "写物理 U 盘需要管理员权限。是否以管理员身份重新启动本工具？",
                    "需要管理员权限", MessageBoxButtons.YesNo, MessageBoxIcon.Information);
                if (r == DialogResult.Yes)
                {
                    try
                    {
                        ProcessStartInfo psi = new ProcessStartInfo(Application.ExecutablePath);
                        psi.UseShellExecute = true;
                        psi.Verb = "runas";
                        psi.Arguments = "--image \"" + imageInfo.Path.Replace("\"", "") + "\"";
                        Process.Start(psi);
                        this.Close();
                    }
                    catch (Exception ex)
                    {
                        MessageBox.Show(this, "无法提升为管理员权限: " + ex.Message, "错误", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    }
                }
                return;
            }

            if (d.Size < imageInfo.Size || d.Size < 4L * 1024L * 1024L * 1024L)
            {
                MessageBox.Show(this, "目标 U 盘容量不足（至少需 4 GiB 且不小于镜像大小）。", "容量不足", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            string msg = string.Format(
                "即将把安装镜像写入以下整块磁盘，并彻底清空其全部数据：\r\n\r\nPhysicalDrive{0}\r\n{1}\r\n容量: {2:F2} GiB\r\n镜像: {3:F2} GiB\r\n\r\n写入模式: raw DD（GPT + UEFI）\r\n\r\n确定继续吗？",
                d.Index, d.Model, d.Size / 1073741824.0, imageInfo.Size / 1073741824.0);
            DialogResult confirm = MessageBox.Show(this, msg, "最终确认", MessageBoxButtons.YesNo, MessageBoxIcon.Warning, MessageBoxDefaultButton.Button2);
            if (confirm != DialogResult.Yes) return;

            busy = true;
            pb.Value = 0;
            lblProgress.Text = "准备写入...";
            UpdateWriteEnabled();
            WriteJob job = new WriteJob();
            job.ImagePath = imageInfo.Path;
            job.ImageSize = imageInfo.Size;
            job.ExpectedSha256 = imageInfo.Sha256;
            job.DiskIndex = d.Index;
            job.VerifyAfter = chkVerify.Checked;
            job.Worker = writeWorker;
            writeWorker.RunWorkerAsync(job);
        }

        private void WriteWorkerDoWork(object sender, DoWorkEventArgs e)
        {
            WriteJob job = (WriteJob)e.Argument;
            try
            {
                UsbWriter.Write(job);
                e.Result = null;
            }
            catch (Exception ex)
            {
                e.Result = ex;
            }
        }

        private delegate void ProgressDelegate(int percent, string status);
        private void WriteWorkerProgress(object sender, ProgressChangedEventArgs e)
        {
            if (this.IsDisposed) return;
            if (this.InvokeRequired)
            {
                this.Invoke(new ProgressDelegate(UpdateProgressUi), new object[] { e.ProgressPercentage, Convert.ToString(e.UserState) });
            }
            else
            {
                UpdateProgressUi(e.ProgressPercentage, Convert.ToString(e.UserState));
            }
        }

        private void UpdateProgressUi(int percent, string status)
        {
            if (percent < 0) percent = 0;
            if (percent > 200) percent = 200;
            pb.Value = percent;
            lblProgress.Text = status;
        }

        private void WriteWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            busy = false;
            Exception ex = e.Result as Exception;
            if (ex != null)
            {
                lblProgress.Text = "写入失败: " + ex.Message;
                MessageBox.Show(this, "写入失败:\r\n" + ex.Message, "失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            else
            {
                pb.Value = 200;
                lblProgress.Text = "制作完成。请安全弹出并重新插拔 U 盘。";
                MessageBox.Show(this,
                    "安装 U 盘制作完成。\r\n\r\n请安全弹出并重新插拔 U 盘；在 3A6000 上关闭 Secure Boot/CSM，选择带 UEFI: 前缀的 U 盘启动。\r\n\r\n注意：若 U 盘容量大于镜像，GPT 备份头位于镜像末尾；多数固件按主 GPT 正常启动。",
                    "完成", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            RefreshDisks();
            UpdateWriteEnabled();
        }
    }

    internal static class Program
    {
        [STAThread]
        private static int Main(string[] args)
        {
            string imageArg = null;
            bool check = false;
            bool silent = false;
            string checkPath = null;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--image" && i + 1 < args.Length) { imageArg = args[i + 1]; i++; }
                else if (args[i] == "--check-image" && i + 1 < args.Length) { check = true; checkPath = args[i + 1]; i++; }
                else if (args[i] == "--silent") silent = true;
            }
            if (check)
            {
                string err;
                ImageInfo info = ImageValidator.Validate(checkPath, out err);
                if (!silent)
                {
                    if (info != null)
                        MessageBox.Show("镜像校验通过:\r\n" + info.Path + "\r\n" + info.Size + " bytes\r\nSHA-256 " + info.Sha256, "校验通过", MessageBoxButtons.OK, MessageBoxIcon.Information);
                    else
                        MessageBox.Show("镜像校验失败:\r\n" + err, "校验失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
                }
                return info != null ? 0 : 1;
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm(imageArg));
            return 0;
        }
    }
}