// Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
// SPDX-License-Identifier: Apache-2.0
// 枢元 OS 安装 U 盘制作工具 v2.3.1（Windows WinForms，.NET Framework 4.x，C# 5；默认进入「铸简台」四幕向导，--classic 用原表单）
// v2.3.0：版本号与 Linux/macOS 的 v2.3.0 对齐（功能同 v2.1.1，另含 CR-029/CR-031/CR-037 安全加固）；三端同一版本口径
// v2.3.1（D1082）：铸简台界面口径与 Linux/macOS 对齐——四幕标题「第N步 · 动作（古典副标）」、选盘只列可用 U 盘
//   （不显示盘符与系统盘/非 U 盘锁定卡）、验卷【用这个镜像】【选择其他镜像…】、确认/完成文案同三端口径、
//   失败页【换一个 U 盘】+ 诊断码 E10 + 默认焦点【安全退出】
// 功能：校验 raw GPT 镜像（SHA-256 + MBR/GPT + GPT CRC32 + 备份头 + p1 EF00），
//       枚举 USB 整盘（含盘符），DD 模式写入整盘并可选读回校验。
// 交互布局与部分工程做法参考 Rufus 4.15 的公开界面/行为（GPLv3，未复制任何代码）：
//   设备/镜像/设置/状态分区、状态横幅、日志面板、拖放镜像、写入后刷新分区表、
//   自动校验镜像、速度与剩余时间显示。
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Text;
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
[assembly: System.Reflection.AssemblyVersion("2.3.1.0")]
[assembly: System.Reflection.AssemblyFileVersion("2.3.1.0")]

namespace ShuyuanUsbMaker
{
    internal sealed class ImageInfo
    {
        public string Path;
        public long Size;
        public string Sha256;
        public bool HasSidecar;
        public ulong TotalSectors;
    }

    internal sealed class DiskInfo
    {
        public int Index;
        public string Model;
        public long Size;
        public string InterfaceType;
        public string Letters;
        public string SerialNumber;
        public string PnpDeviceId;
        public bool IsSystemDisk;   // 仅 DiskEnumerator.GetLockedDisks 使用：标记系统盘（铸简台 v2.3.1 起界面不再展示）

        public override string ToString()
        {
            string letters = string.IsNullOrEmpty(Letters) ? "无盘符" : Letters;
            return string.Format("PhysicalDrive{0} | {1} | {2:F2} GiB | {3} | {4}",
                Index, Model, Size / 1073741824.0, letters, InterfaceType);
        }
    }

    internal sealed class WriteJob
    {
        public string ImagePath;
        public long ImageSize;
        public string ExpectedSha256;
        public int DiskIndex;
        public long ExpectedDiskSize;
        public string ExpectedSerialNumber;
        public string ExpectedPnpDeviceId;
        public bool VerifyAfter;
        public bool UpdateProperties;
        public BackgroundWorker Worker;
    }

    internal static class NativeMethods
    {
        public const uint GENERIC_READ = 0x80000000;
        public const uint GENERIC_WRITE = 0x40000000;
        public const uint FILE_SHARE_READ = 0x00000001;
        public const uint FILE_SHARE_WRITE = 0x00000002;
        public const uint OPEN_EXISTING = 3;
        // D1058：日志安全追加用（OPEN_ALWAYS 不存在则创建；FILE_FLAG_OPEN_REPARSE_POINT 只打开重解析点本身、不跟随）
        public const uint OPEN_ALWAYS = 4;
        public const uint FILE_ATTRIBUTE_DIRECTORY = 0x00000010;
        public const uint FILE_ATTRIBUTE_NORMAL = 0x00000080;
        public const uint FILE_ATTRIBUTE_REPARSE_POINT = 0x00000400;
        public const uint FILE_FLAG_OPEN_REPARSE_POINT = 0x00200000;
        public const uint FILE_FLAG_BACKUP_SEMANTICS = 0x02000000;
        public const int FileAttributeTagInfo = 9;
        public const uint FSCTL_LOCK_VOLUME = 0x00090018;
        public const uint FSCTL_DISMOUNT_VOLUME = 0x00090020;
        // 使缓存的分区表失效并重新枚举设备（winioctl.h: IOCTL_DISK_UPDATE_PROPERTIES）
        public const uint IOCTL_DISK_UPDATE_PROPERTIES = 0x00070160;
        // 卷所在磁盘号（winioctl.h: IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS）
        public const uint IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS = 0x00560000;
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

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern IntPtr FindFirstVolumeW(StringBuilder lpszVolumeName, uint cchBufferLength);

        [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        public static extern bool FindNextVolumeW(IntPtr hFindVolume, StringBuilder lpszVolumeName, uint cchBufferLength);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool FindVolumeClose(IntPtr hFindVolume);

        public static int LastError()
        {
            return Marshal.GetLastWin32Error();
        }

        // D1058：句柄级复核日志文件属性（重解析点 / 目录 / 硬链接数），防止管理员态日志跟随联接点或硬链接写到别处。
        [StructLayout(LayoutKind.Sequential)]
        public struct FILE_ATTRIBUTE_TAG_INFO
        {
            public uint FileAttributes;
            public uint ReparseTag;
        }

        [StructLayout(LayoutKind.Sequential)]
        public struct BY_HANDLE_FILE_INFORMATION
        {
            public uint FileAttributes;
            public uint CreationLow;
            public uint CreationHigh;
            public uint AccessLow;
            public uint AccessHigh;
            public uint WriteLow;
            public uint WriteHigh;
            public uint VolumeSerialNumber;
            public uint FileSizeHigh;
            public uint FileSizeLow;
            public uint NumberOfLinks;
            public uint FileIndexHigh;
            public uint FileIndexLow;
        }

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetFileInformationByHandleEx(SafeFileHandle hFile, int fileInformationClass,
            out FILE_ATTRIBUTE_TAG_INFO lpFileInformation, uint dwBufferSize);

        [DllImport("kernel32.dll", SetLastError = true)]
        public static extern bool GetFileInformationByHandle(SafeFileHandle hFile, out BY_HANDLE_FILE_INFORMATION lpFileInformation);
    }

    internal static class Crc32
    {
        private static readonly uint[] Table = BuildTable();

        private static uint[] BuildTable()
        {
            uint[] t = new uint[256];
            for (uint i = 0; i < 256; i++)
            {
                uint c = i;
                for (int k = 0; k < 8; k++)
                {
                    if ((c & 1) != 0) c = 0xEDB88320u ^ (c >> 1);
                    else c = c >> 1;
                }
                t[i] = c;
            }
            return t;
        }

        public static uint Compute(byte[] data, int offset, int count)
        {
            uint c = 0xFFFFFFFFu;
            for (int i = 0; i < count; i++)
            {
                c = Table[(c ^ data[offset + i]) & 0xFF] ^ (c >> 8);
            }
            return c ^ 0xFFFFFFFFu;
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
                if (string.IsNullOrWhiteSpace(path))
                {
                    error = "镜像文件不存在: " + path;
                    return null;
                }
                // D1081：与 common/shuyuan-verify-image.py 同口径——镜像路径本身不能是符号链接/重解析点
                // （含 WSL 符号链接），且必须在 File.Exists 之前判定（悬空链接也要报「符号链接」而不是「不存在」）。
                if (IsReparsePoint(path))
                {
                    error = "镜像文件不能是符号链接: " + path;
                    return null;
                }
                if (!File.Exists(path))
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
                if ((fi.Length % 512) != 0)
                {
                    error = "镜像大小不是 512 字节扇区的整数倍";
                    return null;
                }

                string expected = null;
                bool hasSidecar = false;
                string shaPath = path + ".sha256";
                if (IsReparsePoint(shaPath))
                {
                    error = "校验文件不能是符号链接: " + shaPath;
                    return null;
                }
                if (File.Exists(shaPath))
                {
                    // D1081：只读首行且首行（不含换行）上限 4096 字节，与 py 的
                    // readline(MAX_SIDECAR_LINE + 2) + line_len > MAX_SIDECAR_LINE 判定同口径。
                    byte[] sbuf = new byte[4098];
                    int sgot = 0;
                    using (FileStream sfs = new FileStream(shaPath, FileMode.Open, FileAccess.Read, FileShare.Read))
                    {
                        while (sgot < sbuf.Length)
                        {
                            int r = sfs.Read(sbuf, sgot, sbuf.Length - sgot);
                            if (r <= 0) break;
                            sgot += r;
                        }
                    }
                    if (sgot == 0)
                    {
                        error = "校验文件为空: " + shaPath;
                        return null;
                    }
                    int nl = Array.IndexOf(sbuf, (byte)'\n', 0, sgot);
                    int lineLen = nl >= 0 ? nl : sgot;
                    if (lineLen > 4096)
                    {
                        error = "校验文件首行过长（上限 4096 字节）: " + shaPath;
                        return null;
                    }
                    string firstLine = Encoding.UTF8.GetString(sbuf, 0, lineLen).Trim();
                    string[] parts = firstLine.Split(new char[] { ' ', '\t' }, StringSplitOptions.RemoveEmptyEntries);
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

                ulong totalSectors = (ulong)(fi.Length / 512);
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
                    // D1081：四个 MBR 分区槽位中至少要有一个 0xEE 保护分区表项（GPT 磁盘的 UEFI 规范要求，py 同口径）。
                    bool hasProtective = false;
                    for (int i = 0; i < 4; i++)
                    {
                        if (mbr[446 + 16 * i + 4] == 0xEE) { hasProtective = true; break; }
                    }
                    if (!hasProtective)
                    {
                        error = "镜像 MBR 缺少 0xEE 保护分区表项";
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

                    uint revision = BitConverter.ToUInt32(hdr, 8);
                    uint headerSize = BitConverter.ToUInt32(hdr, 12);
                    uint headerCrc = BitConverter.ToUInt32(hdr, 16);
                    ulong myLba = BitConverter.ToUInt64(hdr, 24);
                    ulong altLba = BitConverter.ToUInt64(hdr, 32);
                    ulong firstUsableLba = BitConverter.ToUInt64(hdr, 40);
                    ulong lastUsableLba = BitConverter.ToUInt64(hdr, 48);
                    ulong entriesLba = BitConverter.ToUInt64(hdr, 72);
                    uint numEntries = BitConverter.ToUInt32(hdr, 80);
                    uint entrySize = BitConverter.ToUInt32(hdr, 84);
                    uint entriesCrc = BitConverter.ToUInt32(hdr, 88);

                    // D1081：revision 必须为 0x00010000、保留字段（offset 20..23）必须为零（py 同口径）。
                    if (revision != 0x00010000u)
                    {
                        error = string.Format("GPT 头 revision 异常: 0x{0:x8}", revision);
                        return null;
                    }
                    if (headerSize < 92 || headerSize > 512)
                    {
                        error = "GPT 头 headerSize 异常: " + headerSize;
                        return null;
                    }
                    if (hdr[20] != 0 || hdr[21] != 0 || hdr[22] != 0 || hdr[23] != 0)
                    {
                        error = "GPT 头保留字段非零";
                        return null;
                    }
                    if (myLba != 1)
                    {
                        error = "GPT 头 myLBA 应为 1，实际 " + myLba;
                        return null;
                    }
                    if (numEntries < 1 || numEntries > 4096 || entrySize < 128 || entrySize > 1024)
                    {
                        error = "镜像 GPT 头字段异常（分区项数量/大小）";
                        return null;
                    }
                    if (entriesLba <= 1 || entriesLba >= totalSectors)
                    {
                        error = "镜像 GPT 分区表位置超出镜像范围";
                        return null;
                    }

                    byte[] hdrCopy = new byte[headerSize];
                    Array.Copy(hdr, 0, hdrCopy, 0, (int)headerSize);
                    hdrCopy[16] = 0; hdrCopy[17] = 0; hdrCopy[18] = 0; hdrCopy[19] = 0;
                    uint calcHeaderCrc = Crc32.Compute(hdrCopy, 0, (int)headerSize);
                    if (calcHeaderCrc != headerCrc)
                    {
                        error = "GPT 主头 CRC32 不符（头损坏）";
                        return null;
                    }

                    long entriesBytesLong = (long)numEntries * (long)entrySize;
                    if (entriesBytesLong <= 0 || entriesBytesLong > 4L * 1024L * 1024L)
                    {
                        error = "镜像 GPT 分区表长度异常";
                        return null;
                    }
                    if ((ulong)((entriesBytesLong + 511L) / 512L) > firstUsableLba ||
                        entriesLba > firstUsableLba - (ulong)((entriesBytesLong + 511L) / 512L))
                    {
                        error = "GPT 主分区表与可用区重叠或越界";
                        return null;
                    }
                    if (firstUsableLba < 2 || lastUsableLba < firstUsableLba || lastUsableLba >= altLba)
                    {
                        error = "GPT 头可用 LBA 范围异常";
                        return null;
                    }
                    byte[] entries = new byte[entriesBytesLong];
                    fs.Seek((long)(entriesLba * 512UL), SeekOrigin.Begin);
                    ReadFull(fs, entries, entries.Length);
                    uint calcEntriesCrc = Crc32.Compute(entries, 0, entries.Length);
                    if (calcEntriesCrc != entriesCrc)
                    {
                        error = "GPT 分区表项 CRC32 不符（分区表损坏）";
                        return null;
                    }

                    for (int i = 0; i < 16; i++)
                    {
                        if (entries[i] != EspTypeGuid[i])
                        {
                            error = "镜像 p1 不是 EFI System (EF00) 分区";
                            return null;
                        }
                    }
                    // D1081：分区表项语义校验（唯一 GUID 非零/不重复、LBA 范围合法且在可用区内、互不重叠、
                    // 至少一个有效项），与 py 的 _validate_partitions 同口径。
                    string partErr = ValidatePartitions(entries, numEntries, entrySize, firstUsableLba, lastUsableLba);
                    if (partErr != null)
                    {
                        error = partErr;
                        return null;
                    }

                    if (altLba != totalSectors - 1)
                    {
                        error = string.Format("GPT 主头 alternateLBA={0} 与镜像总扇区 {1} 不匹配（镜像可能被截断或有尾部附加数据）",
                            altLba, totalSectors);
                        return null;
                    }
                    byte[] backup = new byte[512];
                    fs.Seek((long)(altLba * 512UL), SeekOrigin.Begin);
                    ReadFull(fs, backup, 512);
                    if (Encoding.ASCII.GetString(backup, 0, 8) != "EFI PART")
                    {
                        error = "镜像末尾缺少 GPT 备份头（镜像可能被截断）";
                        return null;
                    }
                    uint bRevision = BitConverter.ToUInt32(backup, 8);
                    uint bHeaderSize = BitConverter.ToUInt32(backup, 12);
                    uint bHeaderCrc = BitConverter.ToUInt32(backup, 16);
                    ulong bMyLba = BitConverter.ToUInt64(backup, 24);
                    ulong bAltLba = BitConverter.ToUInt64(backup, 32);
                    ulong bFirstUsableLba = BitConverter.ToUInt64(backup, 40);
                    ulong bLastUsableLba = BitConverter.ToUInt64(backup, 48);
                    ulong bEntriesLba = BitConverter.ToUInt64(backup, 72);
                    uint bNumEntries = BitConverter.ToUInt32(backup, 80);
                    uint bEntrySize = BitConverter.ToUInt32(backup, 84);
                    uint bEntriesCrc = BitConverter.ToUInt32(backup, 88);
                    // D1081：备份头 revision / 保留字段 / 磁盘 GUID 也必须与主头一致（py 同口径）。
                    if (bRevision != 0x00010000u)
                    {
                        error = string.Format("GPT 备份头 revision 异常: 0x{0:x8}", bRevision);
                        return null;
                    }
                    if (bHeaderSize < 92 || bHeaderSize > 512 || bMyLba != altLba)
                    {
                        error = "GPT 备份头字段异常";
                        return null;
                    }
                    if (backup[20] != 0 || backup[21] != 0 || backup[22] != 0 || backup[23] != 0)
                    {
                        error = "GPT 备份头保留字段非零";
                        return null;
                    }
                    byte[] bCopy = new byte[bHeaderSize];
                    Array.Copy(backup, 0, bCopy, 0, (int)bHeaderSize);
                    bCopy[16] = 0; bCopy[17] = 0; bCopy[18] = 0; bCopy[19] = 0;
                    if (Crc32.Compute(bCopy, 0, (int)bHeaderSize) != bHeaderCrc)
                    {
                        error = "GPT 备份头 CRC32 不符（备份头损坏）";
                        return null;
                    }
                    if (bAltLba != 1)
                    {
                        error = "GPT 备份头 alternateLBA 应为 1，实际 " + bAltLba;
                        return null;
                    }
                    bool diskGuidSame = true;
                    for (int i = 0; i < 16; i++)
                    {
                        if (backup[56 + i] != hdr[56 + i]) { diskGuidSame = false; break; }
                    }
                    if (!diskGuidSame)
                    {
                        error = "GPT 备份头磁盘 GUID 与主头不一致";
                        return null;
                    }
                    if (bFirstUsableLba != firstUsableLba || bLastUsableLba != lastUsableLba)
                    {
                        error = "GPT 备份头可用 LBA 范围与主头不一致";
                        return null;
                    }
                    if (bNumEntries != numEntries || bEntrySize != entrySize)
                    {
                        error = "GPT 备份头分区项数量/大小与主头不一致";
                        return null;
                    }
                    if (bEntriesCrc != entriesCrc)
                    {
                        error = "GPT 备份分区表项 CRC32 与主头不一致";
                        return null;
                    }
                    long backupBytesLong = (long)bNumEntries * (long)bEntrySize;
                    if (backupBytesLong <= 0 || backupBytesLong > 4L * 1024L * 1024L)
                    {
                        error = "GPT 备份分区表长度异常";
                        return null;
                    }
                    if (bEntriesLba <= bLastUsableLba || bEntriesLba >= altLba)
                    {
                        error = "GPT 备份分区表位置超出镜像范围";
                        return null;
                    }
                    ulong backupEntriesSectors = (ulong)((backupBytesLong + 511L) / 512L);
                    if (backupEntriesSectors > altLba - bEntriesLba)
                    {
                        error = "GPT 备份分区表与备份头重叠或越界";
                        return null;
                    }
                    byte[] backupEntries = new byte[backupBytesLong];
                    fs.Seek((long)(bEntriesLba * 512UL), SeekOrigin.Begin);
                    ReadFull(fs, backupEntries, backupEntries.Length);
                    if (Crc32.Compute(backupEntries, 0, backupEntries.Length) != bEntriesCrc)
                    {
                        error = "GPT 备份分区表项 CRC32 不符（备份分区表损坏）";
                        return null;
                    }
                    for (int i = 0; i < entries.Length; i++)
                    {
                        if (backupEntries[i] != entries[i])
                        {
                            error = "GPT 备份分区表项与主分区表不一致";
                            return null;
                        }
                    }
                }

                // D1081：弱化的替换检测——校验期间镜像被移除或长度改变即失败
                // （py 以 fstat 身份 + 路径 inode 复核，更严；这里至少拦住截断/追加/删除）。
                FileInfo fiAfter = new FileInfo(path);
                if (!fiAfter.Exists || fiAfter.Length != fi.Length)
                {
                    error = "镜像文件在校验期间发生变化（长度改变或已被移除）";
                    return null;
                }

                ImageInfo info = new ImageInfo();
                info.Path = Path.GetFullPath(path);
                info.Size = fi.Length;
                info.Sha256 = actual;
                info.HasSidecar = hasSidecar;
                info.TotalSectors = totalSectors;
                return info;
            }
            catch (Exception ex)
            {
                error = "校验镜像失败: " + ex.Message;
                return null;
            }
        }

        // D1081：路径本身（最终组件）是否带 REPARSE_POINT 属性（NT 符号链接 / junction / WSL 符号链接）。
        // 只判最终组件（父目录里的 junction 不在此列），与 py/perl 的 lstat 语义一致。
        private static bool IsReparsePoint(string path)
        {
            try
            {
                return (File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0;
            }
            catch (FileNotFoundException) { return false; }
            catch (DirectoryNotFoundException) { return false; }
            catch { return false; }
        }

        // D1081：GPT 分区项语义校验，错误文案与 common/shuyuan-verify-image.py 的 _validate_partitions 对齐。
        // 返回 null 表示通过。C# 5 语法（csc 4.0）。
        private static string ValidatePartitions(byte[] entries, uint numEntries, uint entrySize,
            ulong firstUsable, ulong lastUsable)
        {
            HashSet<string> seenUnique = new HashSet<string>(StringComparer.Ordinal);
            List<ulong[]> ranges = new List<ulong[]>();
            for (uint i = 0; i < numEntries; i++)
            {
                int off = (int)(i * entrySize);
                bool empty = true;
                for (int k = 0; k < 16; k++)
                {
                    if (entries[off + k] != 0) { empty = false; break; }
                }
                if (empty) continue;
                bool uniqueZero = true;
                for (int k = 0; k < 16; k++)
                {
                    if (entries[off + 16 + k] != 0) { uniqueZero = false; break; }
                }
                uint idx = i + 1;
                if (uniqueZero)
                {
                    return string.Format("GPT 分区项 {0} 唯一 GUID 为空", idx);
                }
                string key = BitConverter.ToString(entries, off + 16, 16);
                if (!seenUnique.Add(key))
                {
                    return string.Format("GPT 分区项 {0} 唯一 GUID 重复", idx);
                }
                ulong first = BitConverter.ToUInt64(entries, off + 32);
                ulong last = BitConverter.ToUInt64(entries, off + 40);
                if (first > last)
                {
                    return string.Format("GPT 分区项 {0} LBA 范围倒置: {1} > {2}", idx, first, last);
                }
                if (first < firstUsable || last > lastUsable)
                {
                    return string.Format("GPT 分区项 {0} LBA 超出可用区: {1}..{2} (可用 {3}..{4})",
                        idx, first, last, firstUsable, lastUsable);
                }
                ranges.Add(new ulong[] { first, last, (ulong)idx });
            }
            if (ranges.Count == 0)
            {
                return "GPT 没有有效分区项";
            }
            ranges.Sort(delegate(ulong[] a, ulong[] b)
            {
                int c = a[0].CompareTo(b[0]);
                if (c != 0) return c;
                c = a[1].CompareTo(b[1]);
                if (c != 0) return c;
                return a[2].CompareTo(b[2]);
            });
            bool hasPrev = false;
            ulong prevLast = 0;
            for (int i = 0; i < ranges.Count; i++)
            {
                if (hasPrev && ranges[i][0] <= prevLast)
                {
                    return string.Format("GPT 分区项 {0} 与前一分区重叠", ranges[i][2]);
                }
                prevLast = ranges[i][1];
                hasPrev = true;
            }
            return null;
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
            string sysRoot = Path.GetPathRoot(Environment.SystemDirectory);
            if (string.IsNullOrEmpty(sysRoot))
                throw new InvalidOperationException("无法确定系统盘：系统目录路径为空，已禁止枚举 USB 磁盘");
            string drive = sysRoot.TrimEnd('\\');
            string query = string.Format(
                "ASSOCIATORS OF {{Win32_LogicalDisk.DeviceID='{0}'}} WHERE AssocClass=Win32_LogicalDiskToPartition",
                drive);
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(query))
                {
                    foreach (ManagementObject mo in searcher.Get())
                    {
                        object v = mo["DiskIndex"];
                        if (v != null) return Convert.ToInt32(v);
                    }
                }
            }
            catch (Exception ex)
            {
                throw new InvalidOperationException("无法确定系统盘序号，已禁止枚举 USB 磁盘（避免误写系统盘）: " + ex.Message, ex);
            }
            throw new InvalidOperationException("无法从 WMI 获得系统盘 DiskIndex，已禁止枚举 USB 磁盘（避免误写系统盘）");
        }

        public static List<DiskInfo> GetUsbDisks(out string error)
        {
            error = null;
            List<DiskInfo> list = new List<DiskInfo>();
            int systemDisk;
            try
            {
                systemDisk = GetSystemDiskIndex();
            }
            catch (Exception ex)
            {
                error = ex.Message;
                return list;
            }
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT Index, Model, Size, InterfaceType, SerialNumber, PNPDeviceID FROM Win32_DiskDrive"))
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
                        d.SerialNumber = Convert.ToString(mo["SerialNumber"]).Trim();
                        d.PnpDeviceId = Convert.ToString(mo["PNPDeviceID"]).Trim();
                        d.Letters = string.Join(",", GetDriveLettersForDisk(idx).ToArray());
                        list.Add(d);
                    }
                }
            }
            catch (Exception ex)
            {
                list.Clear();
                error = "枚举 USB 磁盘失败（已禁止写入）: " + ex.Message;
                return list;
            }
            list.Sort(delegate(DiskInfo a, DiskInfo b) { return a.Index.CompareTo(b.Index); });
            return list;
        }

        // 列出“不可选的盘”（系统盘、非 USB 盘）。v2.1.0–v2.3.0 的铸简台曾用它画灰置锁定卡；
        // v2.3.1（D1082）起铸简台与 Linux（enum_usb_disks 只列 USB 整盘）/macOS（diskutil external physical）同口径，
        // 界面不再出现系统盘与非 U 盘，本函数保留给后续命令行/诊断复用，绝不影响 GetUsbDisks 的写盘白名单。
        public static List<DiskInfo> GetLockedDisks(out string error)
        {
            error = null;
            List<DiskInfo> list = new List<DiskInfo>();
            int systemDisk;
            try
            {
                systemDisk = GetSystemDiskIndex();
            }
            catch (Exception ex)
            {
                error = ex.Message;
                return list;
            }
            try
            {
                using (ManagementObjectSearcher searcher = new ManagementObjectSearcher(
                    "SELECT Index, Model, Size, InterfaceType FROM Win32_DiskDrive"))
                {
                    foreach (ManagementObject mo in searcher.Get())
                    {
                        string iface = Convert.ToString(mo["InterfaceType"]);
                        int idx = Convert.ToInt32(mo["Index"]);
                        bool isUsb = string.Equals(iface, "USB", StringComparison.OrdinalIgnoreCase);
                        if (isUsb && idx != systemDisk) continue;   // 正常候选 U 盘不在此列
                        long size = 0;
                        object sz = mo["Size"];
                        if (sz != null) long.TryParse(sz.ToString(), out size);
                        DiskInfo d = new DiskInfo();
                        d.Index = idx;
                        d.Model = Convert.ToString(mo["Model"]).Trim();
                        d.Size = size;
                        d.InterfaceType = iface;
                        d.IsSystemDisk = (idx == systemDisk);
                        list.Add(d);
                    }
                }
            }
            catch (Exception ex)
            {
                list.Clear();
                error = "枚举磁盘失败: " + ex.Message;
                return list;
            }
            list.Sort(delegate(DiskInfo a, DiskInfo b)
            {
                if (a.IsSystemDisk != b.IsSystemDisk) return a.IsSystemDisk ? -1 : 1;
                return a.Index.CompareTo(b.Index);
            });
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
        internal const long MinDiskBytes = 4L * 1024L * 1024L * 1024L;
        private const int ErrorNoMoreFiles = 18;
        private const int ErrorNotReady = 21;
        private const int ErrorNoMediaInDevice = 1112;

        private static string FormatEta(double seconds)
        {
            if (double.IsNaN(seconds) || double.IsInfinity(seconds) || seconds < 0) return "--:--";
            int s = (int)Math.Ceiling(seconds);
            if (s >= 3600) return string.Format("{0}:{1:D2}:{2:D2}", s / 3600, (s % 3600) / 60, s % 60);
            return string.Format("{0}:{1:D2}", s / 60, s % 60);
        }

        private static List<string> GetVolumesOnDisk(int diskIndex)
        {
            // 枚举全系统卷（含无盘符的 ESP/恢复分区），用卷磁盘范围判断是否属于目标盘。
            // 只按盘符锁定会漏掉无盘符的 EFI 分区，Windows 会以“访问被拒绝”拦截对整盘的 raw 写入。
            // 枚举/查询失败一律 fail-closed：漏掉目标盘上的任何卷都可能导致 Windows 缓存未卸载而写坏数据。
            List<string> volumes = new List<string>();
            StringBuilder name = new StringBuilder(1024);
            IntPtr find = NativeMethods.FindFirstVolumeW(name, (uint)name.Capacity);
            if (find == NativeMethods.INVALID_HANDLE_VALUE)
            {
                int findErr = NativeMethods.LastError();
                if (findErr == ErrorNoMoreFiles) return volumes;
                throw new IOException("无法枚举系统卷（错误 " + findErr + "），已停止写入以避免漏锁目标盘卷");
            }
            try
            {
                while (true)
                {
                    string vol = name.ToString();
                    // FindFirstVolumeW 返回的路径带结尾反斜杠（如 \\?\Volume{GUID}\）；
                    // 对设备/卷句柄 CreateFileW 需去掉结尾反斜杠，否则打开目录路径会报 ERROR_PATH_NOT_FOUND(3)。
                    if (vol.EndsWith("\\", StringComparison.Ordinal)) vol = vol.Substring(0, vol.Length - 1);
                    IntPtr vh = NativeMethods.CreateFileW(vol, NativeMethods.GENERIC_READ,
                        NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE,
                        IntPtr.Zero, NativeMethods.OPEN_EXISTING, 0, IntPtr.Zero);
                    if (vh == NativeMethods.INVALID_HANDLE_VALUE)
                    {
                        int openErr = NativeMethods.LastError();
                        if (openErr == ErrorNotReady || openErr == ErrorNoMediaInDevice)
                        {
                            // 空读卡器/无介质卷不承载文件系统，不可能属于要写的 U 盘数据卷。
                        }
                        else
                        {
                            throw new IOException("无法读取卷 " + vol + "（错误 " + openErr + "），已停止写入以避免漏锁目标盘卷");
                        }
                    }
                    else
                    {
                        IntPtr buf = Marshal.AllocHGlobal(1024);
                        try
                        {
                            uint ret;
                            if (!NativeMethods.DeviceIoControl(vh, NativeMethods.IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS,
                                IntPtr.Zero, 0, buf, 1024, out ret, IntPtr.Zero))
                            {
                                int ioErr = NativeMethods.LastError();
                                throw new IOException("无法查询卷 " + vol + " 所属磁盘（错误 " + ioErr + "），已停止写入以避免漏锁目标盘卷");
                            }
                            if (ret < 8)
                            {
                                throw new IOException("卷 " + vol + " 的磁盘范围信息不完整，已停止写入");
                            }
                            int count = Marshal.ReadInt32(buf, 0);
                            int maxExtents = (int)((ret - 8) / 24);
                            if (count < 0 || count > maxExtents)
                            {
                                throw new IOException("卷 " + vol + " 的磁盘范围数量异常，已停止写入");
                            }
                            for (int i = 0; i < count; i++)
                            {
                                // VOLUME_DISK_EXTENTS(64 位): 计数占 4 字节 + 4 字节对齐；每个 DISK_EXTENT 24 字节，DiskNumber 在首 4 字节
                                int diskNo = Marshal.ReadInt32(buf, 8 + i * 24);
                                if (diskNo == diskIndex) { volumes.Add(vol); break; }
                            }
                        }
                        finally
                        {
                            Marshal.FreeHGlobal(buf);
                            NativeMethods.CloseHandle(vh);
                        }
                    }
                    if (!NativeMethods.FindNextVolumeW(find, name, (uint)name.Capacity))
                    {
                        int nextErr = NativeMethods.LastError();
                        if (nextErr != ErrorNoMoreFiles)
                            throw new IOException("枚举系统卷时失败（错误 " + nextErr + "），已停止写入以避免漏锁目标盘卷");
                        break;
                    }
                }
            }
            finally { NativeMethods.FindVolumeClose(find); }
            return volumes;
        }

        /// <summary>
        /// 写入前把确认时保存的目标盘身份（序号/容量/序列号/PNPDeviceID）与“此刻”重新枚举的
        /// USB 磁盘列表逐一比对。确认弹窗到点击写入之间用户可能拔插 U 盘，Windows 会把同一个
        /// PhysicalDriveN 序号分配给另一块盘（甚至是内置数据盘）；只信旧序号会静默清空错盘。
        /// 任何枚举失败、目标消失、不再是 USB、容量或身份不符都抛异常，保持写入不会发生。
        /// </summary>
        internal static DiskInfo ValidateTargetSnapshot(WriteJob job, List<DiskInfo> currentDisks, string enumError)
        {
            if (!string.IsNullOrEmpty(enumError))
                throw new IOException("写入前重新枚举 USB 磁盘失败，已拒绝写入: " + enumError);
            if (currentDisks == null)
                throw new IOException("写入前无法获得 USB 磁盘列表，已拒绝写入");
            if (job.ImageSize <= 0 || job.ExpectedDiskSize < MinDiskBytes)
                throw new InvalidOperationException("目标磁盘容量快照无效，请刷新设备后重新选择 U 盘");
            if (job.ImageSize > job.ExpectedDiskSize)
                throw new InvalidOperationException("镜像大于确认时的目标磁盘容量，已拒绝写入");

            DiskInfo found = null;
            for (int i = 0; i < currentDisks.Count; i++)
            {
                if (currentDisks[i] != null && currentDisks[i].Index == job.DiskIndex)
                {
                    found = currentDisks[i];
                    break;
                }
            }
            if (found == null)
                throw new IOException(string.Format(
                    "目标磁盘 PhysicalDrive{0} 已不在当前 USB 磁盘列表中（可能已拔出或盘符序号已变化），请刷新设备后重新选择并确认。",
                    job.DiskIndex));
            if (!string.Equals(found.InterfaceType, "USB", StringComparison.OrdinalIgnoreCase))
                throw new IOException(string.Format(
                    "PhysicalDrive{0} 当前不再是 USB 磁盘（接口类型 {1}），拒绝写入。",
                    job.DiskIndex, found.InterfaceType ?? "unknown"));

            string expectedPnp = (job.ExpectedPnpDeviceId ?? "").Trim();
            string actualPnp = (found.PnpDeviceId ?? "").Trim();
            string expectedSerial = (job.ExpectedSerialNumber ?? "").Trim();
            string actualSerial = (found.SerialNumber ?? "").Trim();
            if (expectedPnp.Length == 0)
                throw new IOException("确认时的目标磁盘缺少 PNPDeviceID 身份标识，无法在写入前复核目标盘，请刷新设备后重选。");
            if (!string.Equals(expectedPnp, actualPnp, StringComparison.OrdinalIgnoreCase) ||
                !string.Equals(expectedSerial, actualSerial, StringComparison.OrdinalIgnoreCase))
                throw new IOException(string.Format(
                    "目标磁盘 PhysicalDrive{0} 的身份与确认时不一致（可能拔插后序号被系统分配给了另一块盘）：\r\n" +
                    "确认时 PNP={1} 序列号={2}\r\n当前 PNP={3} 序列号={4}\r\n已拒绝写入，请刷新设备后重新选择。",
                    job.DiskIndex, expectedPnp, expectedSerial.Length == 0 ? "（空）" : expectedSerial,
                    actualPnp.Length == 0 ? "（空）" : actualPnp, actualSerial.Length == 0 ? "（空）" : actualSerial));
            if (found.Size != job.ExpectedDiskSize)
                throw new IOException(string.Format(
                    "目标磁盘 PhysicalDrive{0} 容量与确认时不一致（确认 {1}，当前 {2}），拒绝写入。",
                    job.DiskIndex, job.ExpectedDiskSize, found.Size));
            if (found.Size < MinDiskBytes)
                throw new IOException(string.Format("目标磁盘 PhysicalDrive{0} 容量不足 4 GiB，拒绝写入。", job.DiskIndex));
            if (job.ImageSize > found.Size)
                throw new IOException(string.Format(
                    "镜像（{0} 字节）大于目标磁盘当前容量（{1} 字节），拒绝写入。", job.ImageSize, found.Size));
            return found;
        }

        public static void Write(WriteJob job)
        {
            if (job == null) throw new InvalidOperationException("写入任务为空");
            if (job.ImageSize <= 0) throw new InvalidOperationException("镜像大小无效");
            if (job.ImageSize > MinDiskBytes * 1024L) throw new InvalidOperationException("镜像大小超出支持范围");

            string enumErr;
            List<DiskInfo> currentDisks = DiskEnumerator.GetUsbDisks(out enumErr);
            ValidateTargetSnapshot(job, currentDisks, enumErr);

            List<IntPtr> volumeLocks = new List<IntPtr>();
            try
            {
                List<string> volumes = GetVolumesOnDisk(job.DiskIndex);
                foreach (string vol in volumes)
                {
                    IntPtr vh = NativeMethods.CreateFileW(vol,
                        NativeMethods.GENERIC_READ | NativeMethods.GENERIC_WRITE,
                        NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE,
                        IntPtr.Zero, NativeMethods.OPEN_EXISTING, 0, IntPtr.Zero);
                    if (vh == NativeMethods.INVALID_HANDLE_VALUE)
                    {
                        int openErr = NativeMethods.LastError();
                        throw new IOException("无法以读写方式打开目标盘卷 " + vol + "（错误 " + openErr + "）。请确认以管理员身份运行并关闭占用该 U 盘的程序。");
                    }
                    // 先登记句柄，后续锁定/卸载失败时 finally 也会关闭并释放卷。
                    volumeLocks.Add(vh);
                    uint ret;
                    bool locked = false;
                    int lockErr = 0;
                    for (int attempt = 0; attempt < 5; attempt++)
                    {
                        locked = NativeMethods.DeviceIoControl(vh, NativeMethods.FSCTL_LOCK_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out ret, IntPtr.Zero);
                        if (locked) break;
                        lockErr = NativeMethods.LastError();
                        Thread.Sleep(150);
                    }
                    if (!locked)
                    {
                        throw new IOException("无法锁定目标盘卷 " + vol + "（错误 " + lockErr + "）。请关闭资源管理器或其他占用该 U 盘的程序后重试。");
                    }
                    if (!NativeMethods.DeviceIoControl(vh, NativeMethods.FSCTL_DISMOUNT_VOLUME, IntPtr.Zero, 0, IntPtr.Zero, 0, out ret, IntPtr.Zero))
                    {
                        int dismountErr = NativeMethods.LastError();
                        throw new IOException("无法卸载目标盘卷 " + vol + "（错误 " + dismountErr + "）。请关闭占用该 U 盘的程序后重试。");
                    }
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
                    if (src.Length != job.ImageSize)
                    {
                        throw new InvalidOperationException(string.Format(
                            "镜像文件大小在写入前发生变化（校验时 {0} 字节，当前 {1} 字节）。请重新校验镜像后再写入。",
                            job.ImageSize, src.Length));
                    }
                    byte[] buf = new byte[1048576];
                    long done = 0;
                    int lastPct = -1;
                    Stopwatch sw = Stopwatch.StartNew();
                    using (SHA256 sourceSha = SHA256.Create())
                    {
                        while (done < job.ImageSize)
                        {
                            int want = (int)Math.Min((long)buf.Length, job.ImageSize - done);
                            int n = src.Read(buf, 0, want);
                            if (n <= 0) break;
                            dst.Write(buf, 0, n);
                            sourceSha.TransformBlock(buf, 0, n, null, 0);
                            done += n;
                            if (job.Worker != null)
                            {
                                int pct = (int)(done * 100 / job.ImageSize);
                                if (pct != lastPct)
                                {
                                    lastPct = pct;
                                    double sec = Math.Max(0.001, sw.Elapsed.TotalSeconds);
                                    double mibps = (done / 1048576.0) / sec;
                                    double remain = (job.ImageSize - done) / 1048576.0 / Math.Max(0.1, mibps);
                                    job.Worker.ReportProgress(Math.Min(100, pct),
                                        string.Format("正在写入… {0:F1}/{1:F1} MiB  {2:F1} MiB/s  剩余约 {3}",
                                            done / 1048576.0, job.ImageSize / 1048576.0, mibps, FormatEta(remain)));
                                }
                            }
                        }
                        sourceSha.TransformFinalBlock(new byte[0], 0, 0);
                        if (done != job.ImageSize)
                        {
                            throw new IOException(string.Format(
                                "镜像写入不完整：期望 {0} 字节，实际仅写入 {1} 字节（源文件可能被截断或读取失败）。",
                                job.ImageSize, done));
                        }
                        string sourceGot = ImageValidator.ToHex(sourceSha.Hash);
                        if (!string.Equals(sourceGot, job.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                        {
                            throw new InvalidOperationException("镜像内容在写入过程中与校验值不一致（文件可能在校验后被修改）。\r\n期望: " +
                                job.ExpectedSha256 + "\r\n实际: " + sourceGot);
                        }
                    }
                    dst.Flush(true);
                    sw.Stop();

                    if (job.UpdateProperties)
                    {
                        uint ret2;
                        NativeMethods.DeviceIoControl(h, NativeMethods.IOCTL_DISK_UPDATE_PROPERTIES,
                            IntPtr.Zero, 0, IntPtr.Zero, 0, out ret2, IntPtr.Zero);
                    }

                    if (job.Worker != null)
                    {
                        job.Worker.ReportProgress(100, string.Format("写入完成（{0:F1} MiB，用时 {1:F1}s）", job.ImageSize / 1048576.0, sw.Elapsed.TotalSeconds));
                    }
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
                        int lastPct = -1;
                        Stopwatch sw = Stopwatch.StartNew();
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
                                if (pct != lastPct)
                                {
                                    lastPct = pct;
                                    double sec = Math.Max(0.001, sw.Elapsed.TotalSeconds);
                                    double mibps = (done / 1048576.0) / sec;
                                    double remain = (job.ImageSize - done) / 1048576.0 / Math.Max(0.1, mibps);
                                    job.Worker.ReportProgress(100 + Math.Min(100, pct),
                                        string.Format("正在读回校验… {0:F1}/{1:F1} MiB  {2:F1} MiB/s  剩余约 {3}",
                                            done / 1048576.0, job.ImageSize / 1048576.0, mibps, FormatEta(remain)));
                                }
                            }
                        }
                        sha.TransformFinalBlock(new byte[0], 0, 0);
                        sw.Stop();
                        string got = ImageValidator.ToHex(sha.Hash);
                        if (!string.Equals(got, job.ExpectedSha256, StringComparison.OrdinalIgnoreCase))
                            throw new InvalidOperationException("读回 SHA-256 不一致\r\n期望: " + job.ExpectedSha256 + "\r\n实际: " + got);
                    }
                }
                if (job.Worker != null) job.Worker.ReportProgress(200, "写入并校验完成");
            }
            catch (UnauthorizedAccessException)
            {
                throw new IOException("写入被 Windows 拒绝（对路径的访问被拒绝）。请确认以管理员身份运行、关闭占用目标 U 盘的程序后重试；如仍失败，请先在“磁盘管理”中清除该 U 盘的旧分区/卷，再重新打开本工具。");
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

    // 日志安全追加（D1058，收口 D977/D978）：本程序常以管理员身份运行，而日志路径是 exe 同目录（普通用户可写）——
    //   ① 先逐级拒绝路径链上的 junction / 符号链接（HasReparsePointInChain）；
    //   ② 再用 CreateFileW + FILE_FLAG_OPEN_REPARSE_POINT 打开（只打开链接本身、不跟随），在句柄上复核属性：
    //      命中重解析点 / 目录 / 硬链接（NumberOfLinks != 1）一律放弃写日志；写也走同一句柄，避免 check→open 竞态；
    //   ③ 只影响日志：任何失败静默返回 false，不弹错、不影响主流程；正常首次运行仍会创建日志文件并追加。
    //   兼容性：.NET Framework 4.x 的 FileStream 没有 FILE_FLAG_OPEN_REPARSE_POINT，必须走 Win32 句柄。
    internal static class LogFile
    {
        private static bool HasReparsePointInChain(string path)
        {
            try
            {
                string full = Path.GetFullPath(path);
                while (!string.IsNullOrEmpty(full))
                {
                    try
                    {
                        if ((File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0) return true;
                    }
                    catch (FileNotFoundException) { }
                    catch (DirectoryNotFoundException) { }
                    string parent = Path.GetDirectoryName(full);
                    if (string.IsNullOrEmpty(parent) || parent == full) break;
                    full = parent;
                }
                return false;
            }
            catch { return true; }
        }

        public static bool AppendLineSafe(string path, string line)
        {
            if (string.IsNullOrEmpty(path)) return false;
            if (HasReparsePointInChain(path)) return false;
            IntPtr raw = NativeMethods.CreateFileW(path, NativeMethods.GENERIC_WRITE,
                NativeMethods.FILE_SHARE_READ | NativeMethods.FILE_SHARE_WRITE, IntPtr.Zero, NativeMethods.OPEN_ALWAYS,
                NativeMethods.FILE_ATTRIBUTE_NORMAL | NativeMethods.FILE_FLAG_OPEN_REPARSE_POINT | NativeMethods.FILE_FLAG_BACKUP_SEMANTICS,
                IntPtr.Zero);
            if (raw == NativeMethods.INVALID_HANDLE_VALUE || raw == IntPtr.Zero) return false;
            using (SafeFileHandle h = new SafeFileHandle(raw, true))
            {
                try
                {
                    NativeMethods.FILE_ATTRIBUTE_TAG_INFO tag;
                    if (!NativeMethods.GetFileInformationByHandleEx(h, NativeMethods.FileAttributeTagInfo, out tag,
                        (uint)Marshal.SizeOf(typeof(NativeMethods.FILE_ATTRIBUTE_TAG_INFO)))) return false;
                    if ((tag.FileAttributes & (NativeMethods.FILE_ATTRIBUTE_REPARSE_POINT | NativeMethods.FILE_ATTRIBUTE_DIRECTORY)) != 0) return false;
                    NativeMethods.BY_HANDLE_FILE_INFORMATION info;
                    if (!NativeMethods.GetFileInformationByHandle(h, out info)) return false;
                    if (info.NumberOfLinks != 1) return false;
                    if ((info.FileAttributes & (NativeMethods.FILE_ATTRIBUTE_REPARSE_POINT | NativeMethods.FILE_ATTRIBUTE_DIRECTORY)) != 0) return false;
                    byte[] bytes = Encoding.UTF8.GetBytes(line + "\r\n");
                    using (FileStream fs = new FileStream(h, FileAccess.Write, 4096, false))
                    {
                        fs.Seek(0, SeekOrigin.End);
                        fs.Write(bytes, 0, bytes.Length);
                        fs.Flush();
                    }
                    return true;
                }
                catch
                {
                    return false;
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
        private CheckBox chkUpdate;
        private Button btnWrite;
        private Label lblBanner;
        private Label lblProgress;
        private ProgressBar pb;
        private TextBox txtLog;
        private Button btnCopyLog;
        private Button btnSaveLog;
        private Label lblFooter;
        private BackgroundWorker validateWorker;
        private BackgroundWorker writeWorker;
        private ImageInfo imageInfo;
        private List<DiskInfo> disks;
        private string diskEnumError = "";
        private WriteJob activeJob;
        private bool busy;
        private bool validating;
        private string doneMessage;
        private int lastWriteBucket = -1;
        private int lastVerifyBucket = -1;
        private readonly string logFilePath;

        public MainForm(string initialImagePath)
        {
            initialImage = initialImagePath;
            logFilePath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "shuyuan-usb-maker.log");
            InitializeComponent();
            try { this.Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath); } catch { }
            this.Load += OnFormLoad;
            this.Shown += OnFormShown;
        }

        private void InitializeComponent()
        {
            this.Text = "枢元 OS 安装 U 盘制作工具 v2.3.1";
            this.ClientSize = new Size(900, 768);
            this.FormBorderStyle = FormBorderStyle.FixedSingle;
            this.MaximizeBox = false;
            this.StartPosition = FormStartPosition.CenterScreen;
            this.Font = new Font("Microsoft YaHei UI", 9F, FontStyle.Regular, GraphicsUnit.Point);
            this.AutoScaleMode = AutoScaleMode.Font;
            this.AllowDrop = true;
            this.DragEnter += OnFormDragEnter;
            this.DragDrop += OnFormDragDrop;

            Label title = new Label();
            title.Text = "枢元 OS 安装 U 盘制作工具 v2.3.1";
            title.Font = new Font("Microsoft YaHei UI", 12F, FontStyle.Bold, GraphicsUnit.Point);
            title.SetBounds(16, 10, 420, 26);
            this.Controls.Add(title);

            Label intro = new Label();
            intro.Text = "将 shuyuan-install-usb.img 原样写入整块 U 盘（DD 镜像模式）。仅列出 USB 磁盘并排除系统盘；未签名镜像需在 3A6000 关闭 Secure Boot 与 CSM。";
            intro.ForeColor = Color.DimGray;
            intro.SetBounds(16, 38, 868, 20);
            this.Controls.Add(intro);

            // ---- 1. 设备（Rufus 顶部“设备”区）----
            GroupBox gbDevice = new GroupBox();
            gbDevice.Text = "设备";
            gbDevice.SetBounds(16, 64, 868, 102);
            this.Controls.Add(gbDevice);

            Label lblDev = new Label();
            lblDev.Text = "设备（仅 USB 整盘，系统盘已排除）";
            lblDev.SetBounds(12, 22, 360, 18);
            gbDevice.Controls.Add(lblDev);

            cmbDisk = new ComboBox();
            cmbDisk.DropDownStyle = ComboBoxStyle.DropDownList;
            cmbDisk.SetBounds(12, 42, 722, 26);
            cmbDisk.SelectedIndexChanged += OnDiskSelectionChanged;
            gbDevice.Controls.Add(cmbDisk);

            btnRefresh = new Button();
            btnRefresh.Text = "刷新设备";
            btnRefresh.SetBounds(744, 40, 112, 28);
            btnRefresh.Click += OnRefreshClick;
            gbDevice.Controls.Add(btnRefresh);

            lblDiskInfo = new Label();
            lblDiskInfo.Text = "未发现 USB 磁盘。请插入 U 盘后点击“刷新设备”。";
            lblDiskInfo.SetBounds(12, 74, 844, 20);
            gbDevice.Controls.Add(lblDiskInfo);

            // ---- 2. 镜像文件（Rufus “引导选择”）----
            GroupBox gbImage = new GroupBox();
            gbImage.Text = "镜像文件（引导选择）";
            gbImage.SetBounds(16, 172, 868, 144);
            this.Controls.Add(gbImage);

            txtImage = new TextBox();
            txtImage.SetBounds(12, 42, 722, 24);
            txtImage.TextChanged += OnImageTextChanged;
            gbImage.Controls.Add(txtImage);

            btnBrowse = new Button();
            btnBrowse.Text = "选择...";
            btnBrowse.SetBounds(744, 40, 112, 28);
            btnBrowse.Click += OnBrowseClick;
            gbImage.Controls.Add(btnBrowse);

            btnValidate = new Button();
            btnValidate.Text = "校验镜像";
            btnValidate.SetBounds(12, 74, 112, 28);
            btnValidate.Click += OnValidateClick;
            gbImage.Controls.Add(btnValidate);

            lblImageInfo = new Label();
            lblImageInfo.Text = "尚未校验镜像。校验项：SHA-256（若有 .sha256）、MBR/GPT 签名、GPT 主/备头 CRC32、p1 EFI System (EF00)。";
            lblImageInfo.SetBounds(134, 70, 722, 66);
            lblImageInfo.Font = new Font("Microsoft YaHei UI", 8.5F, FontStyle.Regular, GraphicsUnit.Point);
            lblImageInfo.ForeColor = Color.DimGray;
            lblImageInfo.AutoEllipsis = true;
            gbImage.Controls.Add(lblImageInfo);

            // ---- 3. 写入设置（Rufus 风格的分区方案/目标系统展示 + 高级选项）----
            GroupBox gbSettings = new GroupBox();
            gbSettings.Text = "写入设置";
            gbSettings.SetBounds(16, 322, 868, 126);
            this.Controls.Add(gbSettings);

            Label lblSpec = new Label();
            lblSpec.Text = "分区方案: GPT    |    目标系统: UEFI (non-CSM)    |    写入模式: DD 镜像模式（raw 直写整盘）    |    文件系统: FAT32（ESP 原样保留）";
            lblSpec.ForeColor = Color.FromArgb(70, 70, 70);
            lblSpec.SetBounds(12, 24, 844, 20);
            gbSettings.Controls.Add(lblSpec);

            chkVerify = new CheckBox();
            chkVerify.Text = "写入后读回校验 SHA-256（较慢，推荐）";
            chkVerify.SetBounds(12, 52, 360, 22);
            chkVerify.Checked = true;
            gbSettings.Controls.Add(chkVerify);

            chkUpdate = new CheckBox();
            chkUpdate.Text = "写入后刷新 Windows 分区表（无需重插即可识别新分区）";
            chkUpdate.SetBounds(390, 52, 466, 22);
            chkUpdate.Checked = true;
            gbSettings.Controls.Add(chkUpdate);

            Label lblConfirm = new Label();
            lblConfirm.Text = "输入 INSTALL 解锁写入：";
            lblConfirm.SetBounds(12, 88, 170, 22);
            gbSettings.Controls.Add(lblConfirm);

            txtConfirm = new TextBox();
            txtConfirm.SetBounds(186, 86, 150, 24);
            txtConfirm.TextChanged += OnConfirmChanged;
            gbSettings.Controls.Add(txtConfirm);

            Label lblDragHint = new Label();
            lblDragHint.Text = "提示：也可以把 .img 镜像文件直接拖进本窗口。";
            lblDragHint.ForeColor = Color.DimGray;
            lblDragHint.SetBounds(352, 88, 504, 22);
            gbSettings.Controls.Add(lblDragHint);

            // ---- 4. 状态（Rufus 的大状态横幅 + 进度）----
            GroupBox gbStatus = new GroupBox();
            gbStatus.Text = "状态";
            gbStatus.SetBounds(16, 454, 868, 118);
            this.Controls.Add(gbStatus);

            lblBanner = new Label();
            lblBanner.Text = "请插入 USB 设备";
            lblBanner.Font = new Font("Microsoft YaHei UI", 12F, FontStyle.Bold, GraphicsUnit.Point);
            lblBanner.TextAlign = ContentAlignment.MiddleCenter;
            lblBanner.BackColor = Color.FromArgb(110, 110, 110);
            lblBanner.ForeColor = Color.White;
            lblBanner.SetBounds(12, 24, 684, 34);
            gbStatus.Controls.Add(lblBanner);

            lblProgress = new Label();
            lblProgress.Text = "就绪。";
            lblProgress.SetBounds(12, 64, 684, 20);
            gbStatus.Controls.Add(lblProgress);

            pb = new ProgressBar();
            pb.SetBounds(12, 88, 684, 18);
            pb.Minimum = 0;
            pb.Maximum = 200;
            pb.Value = 0;
            gbStatus.Controls.Add(pb);

            btnWrite = new Button();
            btnWrite.Text = "开 始";
            btnWrite.Font = new Font("Microsoft YaHei UI", 12F, FontStyle.Bold, GraphicsUnit.Point);
            btnWrite.SetBounds(708, 24, 148, 82);
            btnWrite.Enabled = false;
            btnWrite.Click += OnWriteClick;
            gbStatus.Controls.Add(btnWrite);

            // ---- 5. 日志（借鉴 Rufus 的活动日志）----
            GroupBox gbLog = new GroupBox();
            gbLog.Text = "日志";
            gbLog.SetBounds(16, 578, 868, 152);
            this.Controls.Add(gbLog);

            txtLog = new TextBox();
            txtLog.Multiline = true;
            txtLog.ReadOnly = true;
            txtLog.ScrollBars = ScrollBars.Vertical;
            txtLog.BackColor = Color.White;
            txtLog.Font = new Font("Consolas", 8.25F, FontStyle.Regular, GraphicsUnit.Point);
            txtLog.SetBounds(12, 22, 844, 94);
            gbLog.Controls.Add(txtLog);

            btnCopyLog = new Button();
            btnCopyLog.Text = "复制日志";
            btnCopyLog.SetBounds(12, 120, 100, 24);
            btnCopyLog.Click += OnCopyLogClick;
            gbLog.Controls.Add(btnCopyLog);

            btnSaveLog = new Button();
            btnSaveLog.Text = "保存日志...";
            btnSaveLog.SetBounds(118, 120, 100, 24);
            btnSaveLog.Click += OnSaveLogClick;
            gbLog.Controls.Add(btnSaveLog);

            Label lblLogHint = new Label();
            lblLogHint.Text = "日志自动追加到 exe 同目录 shuyuan-usb-maker.log；“开始”按钮在镜像校验通过并输入 INSTALL 后启用。";
            lblLogHint.ForeColor = Color.DimGray;
            lblLogHint.SetBounds(228, 122, 628, 20);
            gbLog.Controls.Add(lblLogHint);

            lblFooter = new Label();
            lblFooter.Text = "发现 0 个 USB 设备";
            lblFooter.ForeColor = Color.DimGray;
            lblFooter.SetBounds(16, 738, 868, 20);
            this.Controls.Add(lblFooter);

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

        private void OnFormDragEnter(object sender, DragEventArgs e)
        {
            if (e.Data != null && e.Data.GetDataPresent(DataFormats.FileDrop)) e.Effect = DragDropEffects.Copy;
            else e.Effect = DragDropEffects.None;
        }

        private void OnFormDragDrop(object sender, DragEventArgs e)
        {
            if (busy || validating) return;
            string[] files = e.Data.GetData(DataFormats.FileDrop) as string[];
            if (files == null || files.Length == 0) return;
            if (!File.Exists(files[0])) return;
            txtImage.Text = files[0];
            Log("拖入镜像: " + files[0]);
            StartValidate();
        }

        private void OnFormShown(object sender, EventArgs e)
        {
            string msg =
                "本工具将以 DD 原始模式写入整块 U 盘，彻底清空所选 U 盘上的所有分区与数据，且无法恢复。\r\n\r\n" +
                "上机启动前请确认（龙芯 3A6000 主板固件）：\r\n" +
                "  • 关闭 Secure Boot（安全启动）——当前安装镜像未签名\r\n" +
                "  • 关闭 CSM（兼容模式），启动模式设为 UEFI only\r\n" +
                "  • 启动菜单选择带 UEFI: 前缀的 U 盘\r\n\r\n" +
                "写入前请确认：\r\n" +
                "  • 目标磁盘是 U 盘，不是系统盘或数据备份盘\r\n" +
                "  • U 盘内的全部重要数据已备份\r\n" +
                "  • 安装镜像来源可信（将通过 SHA-256 校验）\r\n\r\n" +
                "请选择要执行的操作：";
            Log("显示启动警告弹窗");
            bool proceed = ShowChoice("重要警告", msg, "我已了解，继续使用", "退出工具", true, false);
            if (!proceed)
            {
                Log("用户在启动警告弹窗选择退出");
                this.Close();
                return;
            }
            Log("用户已确认启动警告");
        }

        private bool ShowChoice(string title, string message, string acceptText, string cancelText, bool acceptIsDefault, bool destructiveAccept)
        {
            using (ChoiceDialog dlg = new ChoiceDialog(title, message, acceptText, cancelText, acceptIsDefault, destructiveAccept))
            {
                return dlg.ShowDialog(this) == DialogResult.OK;
            }
        }

        private void OnFormLoad(object sender, EventArgs e)
        {
            Log("枢元 OS 安装 U 盘制作工具 v2.3.1 启动");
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
            Log(string.Format("发现 {0} 个 USB 设备", disks == null ? 0 : disks.Count));
            if (txtImage.TextLength > 0 && File.Exists(txtImage.Text.Trim()))
            {
                StartValidate();
            }
        }

        private void OnImageTextChanged(object sender, EventArgs e)
        {
            imageInfo = null;
            doneMessage = null;
            lblImageInfo.ForeColor = Color.DimGray;
            lblImageInfo.Text = "镜像已改变，正在等待校验或请点击“校验镜像”。";
            UpdateUi();
        }

        // 用户可能输入相对路径（--image 参数/手工输入），而 ImageValidator 返回的是
        // Path.GetFullPath。比较“当前输入是否仍是已校验镜像”前必须两边都归一为绝对路径，
        // 否则校验明明通过，但 UI 永远停在“请选择并校验镜像”，开始按钮被锁死。
        internal static bool PathsEqual(string a, string b)
        {
            string na = NormalizeImagePath(a);
            string nb = NormalizeImagePath(b);
            if (na.Length == 0 || nb.Length == 0) return false;
            return string.Equals(na, nb, StringComparison.OrdinalIgnoreCase);
        }

        private static string NormalizeImagePath(string p)
        {
            if (string.IsNullOrWhiteSpace(p)) return "";
            try
            {
                return Path.GetFullPath(p.Trim());
            }
            catch
            {
                return "";
            }
        }

        private void OnBrowseClick(object sender, EventArgs e)
        {
            if (busy || validating) return;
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
                    Log("选择镜像: " + dlg.FileName);
                    StartValidate();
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
            StartValidate();
        }

        private void StartValidate()
        {
            string path = txtImage.Text.Trim();
            if (path.Length == 0) return;
            if (busy || validateWorker.IsBusy) return;
            doneMessage = null;
            validating = true;
            imageInfo = null;
            lblImageInfo.ForeColor = Color.DimGray;
            lblImageInfo.Text = "正在校验镜像（SHA-256 / GPT CRC32 / 备份头 / 分区）...";
            Log("开始校验镜像: " + path);
            validateWorker.RunWorkerAsync(path);
            UpdateUi();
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
            validating = false;
            if (e.Error != null)
            {
                lblImageInfo.ForeColor = Color.Firebrick;
                lblImageInfo.Text = "校验异常: " + e.Error.Message;
                imageInfo = null;
                Log("校验异常: " + e.Error.Message);
                UpdateUi();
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
                Log("校验失败: " + err.Replace("\r\n", " | "));
            }
            else if (!PathsEqual(path, txtImage.Text) &&
                     !PathsEqual(info.Path, txtImage.Text))
            {
                imageInfo = null;
                lblImageInfo.ForeColor = Color.Firebrick;
                lblImageInfo.Text = "镜像路径已变化，请重新校验。";
                Log("镜像路径已变化，丢弃本次校验结果");
            }
            else
            {
                imageInfo = info;
                lblImageInfo.ForeColor = Color.DarkGreen;
                lblImageInfo.Text = string.Format(
                    "校验通过 ✓  大小 {0:F2} GiB | GPT 主/备份头与 CRC32 正常 | p1 = EFI System (EF00)\r\nSHA-256 {1}{2}",
                    info.Size / 1073741824.0, info.Sha256,
                    info.HasSidecar ? "（已匹配 .sha256）" : "（无旁路 .sha256）");
                Log(string.Format("校验通过: {0} bytes ({1:F2} GiB), SHA-256 {2}{3}; GPT 主/备头、CRC32、p1 EF00 均通过",
                    info.Size, info.Size / 1073741824.0, info.Sha256,
                    info.HasSidecar ? "（匹配 .sha256）" : "（无旁路 .sha256）"));
            }
            UpdateUi();
        }

        private void OnRefreshClick(object sender, EventArgs e)
        {
            doneMessage = null;
            RefreshDisks();
            Log(string.Format("刷新设备列表: 发现 {0} 个 USB 设备", disks == null ? 0 : disks.Count));
        }

        private void RefreshDisks()
        {
            DiskInfo previous = cmbDisk.SelectedItem as DiskInfo;
            int prevIdx = previous != null ? previous.Index : -1;
            string enumErr;
            disks = DiskEnumerator.GetUsbDisks(out enumErr);
            diskEnumError = enumErr ?? "";
            if (diskEnumError.Length > 0) Log("磁盘枚举失败: " + diskEnumError);
            cmbDisk.Items.Clear();
            foreach (DiskInfo d in disks) cmbDisk.Items.Add(d);
            if (cmbDisk.Items.Count > 0)
            {
                int sel = 0;
                if (prevIdx >= 0)
                {
                    for (int i = 0; i < disks.Count; i++)
                    {
                        if (disks[i].Index == prevIdx) { sel = i; break; }
                    }
                }
                cmbDisk.SelectedIndex = sel;
            }
            lblFooter.Text = diskEnumError.Length > 0 ? "USB 设备枚举失败，已禁止写入" :
                string.Format("发现 {0} 个 USB 设备", disks.Count);
            UpdateDiskInfo();
            UpdateUi();
        }

        private void OnDiskSelectionChanged(object sender, EventArgs e)
        {
            doneMessage = null;
            UpdateDiskInfo();
            UpdateUi();
        }

        private void UpdateDiskInfo()
        {
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            if (d == null)
            {
                if (!string.IsNullOrEmpty(diskEnumError))
                    lblDiskInfo.Text = "无法安全枚举 USB 磁盘：" + diskEnumError;
                else if (disks == null || disks.Count == 0)
                    lblDiskInfo.Text = "未发现 USB 磁盘。请插入 U 盘后点击“刷新设备”。";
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
            string letters = string.IsNullOrEmpty(d.Letters) ? "无盘符" : d.Letters;
            lblDiskInfo.Text = string.Format("已选: PhysicalDrive{0} | {1} | {2:F2} GiB | 盘符 {3}{4}",
                d.Index, d.Model, d.Size / 1073741824.0, letters, extra);
        }

        private void OnConfirmChanged(object sender, EventArgs e)
        {
            doneMessage = null;
            UpdateUi();
        }

        private void SetBanner(string text, Color back)
        {
            lblBanner.Text = text;
            lblBanner.BackColor = back;
        }

        private void UpdateUi()
        {
            bool hasDisk = disks != null && disks.Count > 0;
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            bool imgOk = imageInfo != null && PathsEqual(txtImage.Text, imageInfo.Path);
            bool diskOk = false;
            if (imgOk && d != null && d.Size >= imageInfo.Size && d.Size >= 4L * 1024L * 1024L * 1024L) diskOk = true;

            btnBrowse.Enabled = !busy && !validating;
            btnValidate.Enabled = !busy && !validating && !validateWorker.IsBusy;
            btnRefresh.Enabled = !busy && !validating;
            cmbDisk.Enabled = !busy && !validating;
            txtConfirm.Enabled = !busy;
            chkVerify.Enabled = !busy;
            chkUpdate.Enabled = !busy;

            bool ready = !busy && !validating && imgOk && diskOk && txtConfirm.Text == "INSTALL";
            btnWrite.Enabled = ready;

            if (busy) return;
            if (validating)
            {
                SetBanner("正在校验镜像…", Color.FromArgb(96, 96, 96));
                lblProgress.Text = "请稍候，正在计算 SHA-256 并校验 GPT 结构（主/备头、CRC32、p1 EF00）。";
                return;
            }
            if (doneMessage != null)
            {
                SetBanner(doneMessage, Color.FromArgb(22, 120, 60));
                return;
            }
            if (!hasDisk)
            {
                SetBanner("请插入 USB 设备", Color.FromArgb(110, 110, 110));
                lblProgress.Text = "未发现 USB 磁盘；插入 U 盘后点击“刷新设备”。";
            }
            else if (!imgOk)
            {
                SetBanner("请选择并校验镜像", Color.FromArgb(110, 110, 110));
                lblProgress.Text = "校验项：SHA-256（若有 .sha256）、MBR/GPT 签名、GPT CRC32、备份 GPT 头、p1 EF00。";
            }
            else if (!diskOk)
            {
                SetBanner("目标 U 盘容量不足或未选择", Color.FromArgb(180, 95, 0));
                lblProgress.Text = "请选择容量 ≥ 4 GiB 且不小于镜像的 USB 磁盘。";
            }
            else if (txtConfirm.Text != "INSTALL")
            {
                SetBanner("就绪 — 输入 INSTALL 解锁写入", Color.FromArgb(150, 110, 0));
                lblProgress.Text = "镜像校验通过；解锁后点击“开始”写入。";
            }
            else
            {
                SetBanner("就绪 — 可以开始写入", Color.FromArgb(22, 120, 60));
                lblProgress.Text = "点击“开始”后将再次确认目标磁盘信息。";
            }
        }

        private void Log(string msg)
        {
            string line = string.Format("[{0:HH:mm:ss}] {1}", DateTime.Now, msg);
            if (txtLog != null)
            {
                if (txtLog.TextLength > 200000) txtLog.Clear();
                txtLog.AppendText(line + "\r\n");
            }
            try
            {
                // D1058：改走句柄级校验的安全追加（拒绝重解析点/硬链接/目录），不再裸 File.AppendAllText。
                LogFile.AppendLineSafe(logFilePath, line);
            }
            catch
            {
            }
        }

        private void OnCopyLogClick(object sender, EventArgs e)
        {
            try
            {
                if (txtLog.TextLength > 0)
                {
                    Clipboard.SetText(txtLog.Text);
                    Log("日志已复制到剪贴板");
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show(this, "复制日志失败: " + ex.Message, "提示", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        }

        private void OnSaveLogClick(object sender, EventArgs e)
        {
            using (SaveFileDialog dlg = new SaveFileDialog())
            {
                dlg.Title = "保存制作日志";
                dlg.Filter = "日志文件 (*.log)|*.log|文本文件 (*.txt)|*.txt|所有文件 (*.*)|*.*";
                dlg.FileName = "shuyuan-usb-maker-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".log";
                if (dlg.ShowDialog(this) == DialogResult.OK)
                {
                    try
                    {
                        File.WriteAllText(dlg.FileName, txtLog.Text, Encoding.UTF8);
                        Log("日志已保存: " + dlg.FileName);
                    }
                    catch (Exception ex)
                    {
                        MessageBox.Show(this, "保存日志失败: " + ex.Message, "提示", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                    }
                }
            }
        }

        private void OnWriteClick(object sender, EventArgs e)
        {
            if (busy) return;
            DiskInfo d = cmbDisk.SelectedItem as DiskInfo;
            if (imageInfo == null || d == null || txtConfirm.Text != "INSTALL") return;

            if (!Program.IsAdministrator())
            {
                MessageBox.Show(this, "写物理 U 盘需要管理员权限，请右键“以管理员身份运行”本工具。", "需要管理员权限", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return;
            }

            if (d.Size < imageInfo.Size || d.Size < 4L * 1024L * 1024L * 1024L)
            {
                MessageBox.Show(this, "目标 U 盘容量不足（至少需 4 GiB 且不小于镜像大小）。", "容量不足", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return;
            }

            string letters = string.IsNullOrEmpty(d.Letters) ? "无盘符" : d.Letters;
            string msg = string.Format(
                "即将把安装镜像写入以下整块磁盘，并彻底清空其全部数据（不可恢复）：\r\n\r\n" +
                "目标磁盘: PhysicalDrive{0}\r\n" +
                "型号: {1}\r\n" +
                "容量: {2:F2} GiB\r\n" +
                "盘符: {3}\r\n" +
                "镜像: {4}\r\n" +
                "镜像大小: {5:F2} GiB\r\n" +
                "写入模式: DD 镜像模式（raw 直写，GPT + UEFI）\r\n" +
                "写入后读回校验 SHA-256: {6}\r\n" +
                "写入后刷新 Windows 分区表: {7}\r\n\r\n" +
                "上机启动提示：在 3A6000 主板固件中关闭 Secure Boot 与 CSM（UEFI only），启动菜单选带 UEFI: 前缀的 U 盘。\r\n\r\n" +
                "请再次核对目标磁盘，并选择要执行的操作：",
                d.Index, d.Model, d.Size / 1073741824.0, letters, imageInfo.Path, imageInfo.Size / 1073741824.0,
                chkVerify.Checked ? "是" : "否", chkUpdate.Checked ? "是" : "否");
            bool proceed = ShowChoice("写入前再次提醒", msg, "继续写入（清空该 U 盘）", "取消", false, true);
            if (!proceed)
            {
                Log("用户在写入前提醒弹窗选择取消");
                return;
            }

            busy = true;
            doneMessage = null;
            lastWriteBucket = -1;
            lastVerifyBucket = -1;
            pb.Value = 0;
            lblProgress.Text = "准备写入...";
            UpdateUi();
            SetBanner("正在写入… 0%", Color.FromArgb(30, 90, 160));

            WriteJob job = new WriteJob();
            job.ImagePath = imageInfo.Path;
            job.ImageSize = imageInfo.Size;
            job.ExpectedSha256 = imageInfo.Sha256;
            job.DiskIndex = d.Index;
            job.ExpectedDiskSize = d.Size;
            job.ExpectedSerialNumber = d.SerialNumber ?? "";
            job.ExpectedPnpDeviceId = d.PnpDeviceId ?? "";
            job.VerifyAfter = chkVerify.Checked;
            job.UpdateProperties = chkUpdate.Checked;
            job.Worker = writeWorker;
            activeJob = job;

            Log(string.Format("开始写入: PhysicalDrive{0} ({1}, {2:F2} GiB, 盘符 {3}) <- {4} ({5:F2} GiB) verify={6} refresh={7}",
                d.Index, d.Model, d.Size / 1073741824.0, letters, imageInfo.Path, imageInfo.Size / 1073741824.0,
                chkVerify.Checked, chkUpdate.Checked));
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
            if (percent <= 100)
            {
                int bucket = percent / 10;
                if (bucket != lastWriteBucket)
                {
                    lastWriteBucket = bucket;
                    SetBanner(string.Format("正在写入… {0}%", Math.Min(100, percent)), Color.FromArgb(30, 90, 160));
                    Log("[写入] " + status);
                }
            }
            else
            {
                int vp = Math.Min(100, percent - 100);
                int bucket = vp / 10;
                if (bucket != lastVerifyBucket)
                {
                    lastVerifyBucket = bucket;
                    SetBanner(string.Format("正在读回校验… {0}%", vp), Color.FromArgb(30, 90, 160));
                    Log("[校验] " + status);
                }
            }
        }

        private void WriteWorkerCompleted(object sender, RunWorkerCompletedEventArgs e)
        {
            busy = false;
            Exception ex = e.Result as Exception;
            if (ex != null)
            {
                SetBanner("写入失败 ✗", Color.FromArgb(170, 40, 40));
                lblProgress.Text = "写入失败: " + ex.Message;
                Log("写入失败: " + ex.Message.Replace("\r\n", " | "));
                MessageBox.Show(this, "写入失败:\r\n" + ex.Message, "失败", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            else
            {
                pb.Value = 200;
                lblProgress.Text = "制作完成。请安全弹出并重新插拔 U 盘。";
                Log("写入完成: 全部步骤成功。");
            }
            RefreshDisks();
            if (ex == null)
            {
                doneMessage = "制作完成 ✓ 可安全弹出 U 盘";
                SetBanner(doneMessage, Color.FromArgb(22, 120, 60));
                UpdateUi();
                MessageBox.Show(this,
                    "安装 U 盘制作完成。\r\n\r\n请安全弹出并重新插拔 U 盘；在 3A6000 上关闭 Secure Boot/CSM，选择带 UEFI: 前缀的 U 盘启动。\r\n\r\n注意：若 U 盘容量大于镜像，GPT 备份头位于镜像末尾；多数固件按主 GPT 正常启动。",
                    "完成", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            else
            {
                UpdateUi();
            }
        }
    }

    /// <summary>
    /// 统一的自定义确认/警告弹窗：显式按钮文案（避免“是/否”含义不清），默认按钮与取消键可配置。
    /// </summary>
    internal sealed class ChoiceDialog : Form
    {
        public ChoiceDialog(string title, string message, string acceptText, string cancelText, bool acceptIsDefault, bool destructiveAccept)
        {
            this.Text = title;
            this.FormBorderStyle = FormBorderStyle.FixedDialog;
            this.MaximizeBox = false;
            this.MinimizeBox = false;
            this.ShowInTaskbar = false;
            this.StartPosition = FormStartPosition.CenterParent;
            this.Font = new Font("Microsoft YaHei UI", 9.5F, FontStyle.Regular, GraphicsUnit.Point);
            this.BackColor = Color.White;
            this.Icon = System.Drawing.Icon.ExtractAssociatedIcon(Application.ExecutablePath);

            PictureBox pic = new PictureBox();
            pic.Image = SystemIcons.Warning.ToBitmap();
            pic.Size = new Size(32, 32);
            pic.Location = new Point(22, 24);
            this.Controls.Add(pic);

            const int TextWidth = 520;
            Label lbl = new Label();
            lbl.Text = message;
            lbl.Font = new Font("Microsoft YaHei UI", 9.5F, FontStyle.Regular, GraphicsUnit.Point);
            lbl.AutoSize = false;
            Size textSize = TextRenderer.MeasureText(message, lbl.Font, new Size(TextWidth, 2000), TextFormatFlags.WordBreak);
            lbl.Size = new Size(TextWidth, textSize.Height + 6);
            lbl.Location = new Point(68, 22);
            this.Controls.Add(lbl);

            Font btnFont = new Font("Microsoft YaHei UI", 9.5F, FontStyle.Regular, GraphicsUnit.Point);
            Button btnAccept = new Button();
            btnAccept.Text = acceptText;
            btnAccept.Font = new Font(btnFont, destructiveAccept ? FontStyle.Bold : FontStyle.Regular);
            if (destructiveAccept)
            {
                btnAccept.BackColor = Color.FromArgb(180, 35, 35);
                btnAccept.ForeColor = Color.White;
                btnAccept.FlatStyle = FlatStyle.Flat;
                btnAccept.FlatAppearance.BorderColor = Color.FromArgb(140, 20, 20);
            }
            int acceptWidth = Math.Max(150, TextRenderer.MeasureText(acceptText, btnAccept.Font).Width + 34);
            int cancelWidth = Math.Max(110, TextRenderer.MeasureText(cancelText, btnFont).Width + 34);
            int buttonTop = lbl.Top + lbl.Height + 16;
            int clientWidth = Math.Max(600, 68 + TextWidth + 26);
            btnAccept.SetBounds(clientWidth - 24 - cancelWidth - 12 - acceptWidth, buttonTop, acceptWidth, 32);
            btnAccept.DialogResult = DialogResult.None;
            btnAccept.Click += delegate { this.DialogResult = DialogResult.OK; this.Close(); };
            this.Controls.Add(btnAccept);

            Button btnCancel = new Button();
            btnCancel.Text = cancelText;
            btnCancel.Font = btnFont;
            btnCancel.SetBounds(clientWidth - 24 - cancelWidth, buttonTop, cancelWidth, 32);
            btnCancel.DialogResult = DialogResult.Cancel;
            this.Controls.Add(btnCancel);

            this.ClientSize = new Size(clientWidth, buttonTop + 32 + 20);
            this.CancelButton = btnCancel;
            this.AcceptButton = acceptIsDefault ? btnAccept : btnCancel;
            this.ActiveControl = acceptIsDefault ? (Control)btnAccept : btnCancel;
        }
    }

    // =====================================================================
    // 铸简台（小白四幕向导）：选玉（选择 U 盘）→ 验卷（选择安装镜像）→
    // 铭刻（开始制作）→ 封验（制作完成）。古典叙事、现代工程：
    // 主文案全白话，不出现 /dev/sdX、PhysicalDrive、DD、ISO、GPT、EF00 等术语；
    // 底层仍走 ImageValidator（四重校验）+ UsbWriter（raw 写入 + 读回校验，失败 fail-closed）。
    // 默认启动即进入本向导（--classic 回原表单）；--zhuojian 保留为兼容参数；
    // --zhuojian-preview <dir> 离屏导出预览图（不需要管理员）。--no-elevate 仅用于界面冒烟。
    // v2.3.1（D1082）口径对齐：四幕标题与 Linux（zenity）/macOS（osascript）逐字同口径
    //   「第一步 · 选择 U 盘（选玉）」「第二步 · 选择安装镜像（验卷）」「第三步 · 开始制作（铭刻）」
    //   「第四步 · 制作完成（封验）」；选盘只列可用的 USB 整盘（不显示盘符、不显示系统盘/非 U 盘锁定卡，
    //   与 Linux enum_usb_disks / macOS diskutil external physical 一致）；单盘自动选中、多盘必须亲自点选；
    //   验卷【用这个镜像】【选择其他镜像…】（无「上一步」，与 Linux/macOS 弹窗一致）；
    //   确认幕【止 · 取消】【准 · 开始制作】（默认焦点【止】）；完成幕【再做一个】【完成】；
    //   失败页【重试】【换一个 U 盘】【保存诊断】【安全退出】（默认焦点【安全退出】，诊断码 E01–E10）。
    //   本窗体是常驻单窗自绘（玄青鎏金），故比 Linux/macOS 的一次性弹窗多两处承载：常驻【刷新】按钮、
    //   「正在制作」实时进度幕（Linux 为脉冲进度条、macOS 无进度）；其余文案与按钮口径三端一致。
    // =====================================================================
    internal sealed class YingshiButton
    {
        public int Id;
        public string Text;
        public Rectangle Rect;
        public bool Primary;
    }

    internal sealed class YingshiForm : Form
    {
        private const int VIEW_DISK = 0, VIEW_IMAGE = 1, VIEW_CONFIRM = 2, VIEW_MAKING = 3, VIEW_FAILED = 4, VIEW_DONE = 5;
        private const int B_REFRESH = 1, B_NEXT = 2, B_BROWSE = 4, B_CANCEL = 5, B_START = 6,
            B_RETRY = 7, B_SWAP = 8, B_EXIT = 9, B_AGAIN = 10, B_DONE = 11, B_SAVE = 12, B_USE = 13;

        private static readonly Color ColBg = Color.FromArgb(11, 34, 36);
        private static readonly Color ColGold = Color.FromArgb(216, 181, 106);
        private static readonly Color ColPaleGold = Color.FromArgb(240, 215, 154);
        private static readonly Color ColJade = Color.FromArgb(243, 231, 204);
        private static readonly Color ColJadeDim = Color.FromArgb(202, 212, 200);
        private static readonly Color ColMuted = Color.FromArgb(150, 170, 165);
        private static readonly Color ColDim = Color.FromArgb(98, 114, 112);
        private static readonly Color ColCinnabar = Color.FromArgb(193, 74, 54);
        private static readonly Color ColOk = Color.FromArgb(152, 214, 152);

        private static readonly string FontName = PickFont();
        private static readonly Dictionary<string, Font> FontCache = new Dictionary<string, Font>();

        private int view = VIEW_DISK;
        private bool previewMode;
        private string imagePath = "";
        private ImageInfo imageInfo;
        private string imageError = "";
        private bool validating;
        private List<DiskInfo> disks = new List<DiskInfo>();
        private string diskError = "";
        private bool scanning;
        private int selectedIndex = -1;
        private int hoverBtn = -1;
        private int hoverCard = -1;   // 当前悬停卡片对应的 DiskInfo.Index（不是列表下标）
        private List<YingshiButton> buttons = new List<YingshiButton>();
        private List<Rectangle> cardRects = new List<Rectangle>();
        private List<int> cardDiskIds = new List<int>();
        private bool writing;
        private int progress;
        private string failMessage = "";
        private string failDiag = "";
        private string diagSaved = "";
        private int taijiAngle = 0;
        private System.Windows.Forms.Timer taijiTimer;
        private BackgroundWorker scanWorker, validateWorker, writeWorker;

        public YingshiForm(string initialImage)
        {
            this.Text = "枢元启动盘制作 · 铸简台";
            this.ClientSize = new Size(980, 660);
            this.FormBorderStyle = FormBorderStyle.FixedSingle;
            this.MaximizeBox = false;
            this.StartPosition = FormStartPosition.CenterScreen;
            this.BackColor = ColBg;
            this.KeyPreview = true;
            this.DoubleBuffered = true;
            this.SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
            this.imagePath = string.IsNullOrEmpty(initialImage) ? FindDefaultImage() : initialImage;

            scanWorker = new BackgroundWorker();
            scanWorker.DoWork += delegate(object s, DoWorkEventArgs e)
            {
                string e1; List<DiskInfo> list = DiskEnumerator.GetUsbDisks(out e1);
                e.Result = new object[] { list, e1 ?? "" };
            };
            scanWorker.RunWorkerCompleted += delegate(object s, RunWorkerCompletedEventArgs e)
            {
                scanning = false;
                if (e.Error == null && e.Result is object[])
                {
                    object[] r = (object[])e.Result;
                    disks = (List<DiskInfo>)r[0];
                    diskError = (string)r[1];
                    DiskInfo kept = GetSelectedDisk();
                    if (kept == null || !IsDiskEligible(kept))
                    {
                        selectedIndex = -1;
                        if (disks.Count == 1 && IsDiskEligible(disks[0])) selectedIndex = disks[0].Index;
                    }
                }
                else
                {
                    diskError = "读取 U 盘列表时出错，请重新插拔 U 盘后点【刷新】。";
                }
                Invalidate();
            };

            validateWorker = new BackgroundWorker();
            validateWorker.DoWork += delegate(object s, DoWorkEventArgs e)
            {
                string path = (string)e.Argument;
                string err;
                ImageInfo info = ImageValidator.Validate(path, out err);
                e.Result = new object[] { path, info, err ?? "" };
            };
            validateWorker.RunWorkerCompleted += delegate(object s, RunWorkerCompletedEventArgs e)
            {
                validating = false;
                if (e.Error != null)
                {
                    imageInfo = null;
                    imageError = "请重新下载安装包";
                }
                else if (e.Result is object[])
                {
                    object[] r = (object[])e.Result;
                    string p = (string)r[0];
                    if (PathsEqual(p, imagePath))
                    {
                        if (r[1] is ImageInfo) { imageInfo = (ImageInfo)r[1]; imageError = ""; }
                        else { imageInfo = null; imageError = FriendlyImageError((string)r[2]); }
                        DiskInfo sel = GetSelectedDisk();
                        if (sel != null && !IsDiskEligible(sel)) selectedIndex = -1;
                        if (selectedIndex < 0 && disks.Count == 1 && IsDiskEligible(disks[0])) selectedIndex = disks[0].Index;
                    }
                }
                Invalidate();
            };

            writeWorker = new BackgroundWorker();
            writeWorker.WorkerReportsProgress = true;
            writeWorker.WorkerSupportsCancellation = false;
            writeWorker.DoWork += delegate(object s, DoWorkEventArgs e)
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
            };
            writeWorker.ProgressChanged += delegate(object s, ProgressChangedEventArgs e)
            {
                int p = Math.Max(0, Math.Min(200, e.ProgressPercentage));
                if (p > progress) progress = p;   // 进度只前进不倒退
                if (view == VIEW_MAKING) Invalidate();
            };
            writeWorker.RunWorkerCompleted += delegate(object s, RunWorkerCompletedEventArgs e)
            {
                writing = false;
                if (e.Error != null || e.Result is Exception)
                {
                    Exception ex = e.Error != null ? e.Error : (Exception)e.Result;
                    string msg = ex != null ? (ex.Message ?? "") : "";
                    Fail(TranslateWriteError(msg), ClassifyDiag(msg));
                }
                else
                {
                    progress = 200;
                    view = VIEW_DONE;
                    Invalidate();
                }
            };

            // 太极微动：只在“正在制作”幕推进角度，其余幕空转（每 120ms 一次，开销可忽略）
            taijiTimer = new System.Windows.Forms.Timer();
            taijiTimer.Interval = 120;
            taijiTimer.Tick += delegate(object s, EventArgs e)
            {
                if (view == VIEW_MAKING)
                {
                    taijiAngle = (taijiAngle + 15) % 360;
                    Invalidate();
                }
            };
        }

        // ---------------- 小工具 ----------------
        private static string PickFont()
        {
            foreach (string n in new string[] { "Microsoft YaHei UI", "Microsoft YaHei", "SimHei", "SimSun" })
            {
                try { using (FontFamily ff = new FontFamily(n)) { return n; } }
                catch { }
            }
            return SystemFonts.DefaultFont.FontFamily.Name;
        }

        private static Font F(float px, bool bold)
        {
            string key = px.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) + (bold ? "b" : "r");
            Font f;
            if (!FontCache.TryGetValue(key, out f))
            {
                f = new Font(FontName, px, bold ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel);
                FontCache[key] = f;
            }
            return f;
        }

        private static string FormatGb(long bytes)
        {
            double g = bytes / 1000000000.0;
            if (g >= 1) return g.ToString("0.#", System.Globalization.CultureInfo.InvariantCulture) + " GB";
            return (bytes / 1000000.0).ToString("0", System.Globalization.CultureInfo.InvariantCulture) + " MB";
        }

        private static bool PathsEqual(string a, string b)
        {
            try { return string.Equals(Path.GetFullPath(a), Path.GetFullPath(b), StringComparison.OrdinalIgnoreCase); }
            catch { return string.Equals(a ?? "", b ?? "", StringComparison.OrdinalIgnoreCase); }
        }

        private static string FindDefaultImage()
        {
            string name = "shuyuan-install-usb.img";
            List<string> cands = new List<string>();
            try { cands.Add(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, name)); } catch { }
            string cwd = Environment.CurrentDirectory;
            try
            {
                cands.Add(Path.Combine(cwd, name));
                cands.Add(Path.Combine(cwd, "release", "installer", name));
                cands.Add(Path.Combine(cwd, "downloads", "usb-maker", name));
                string p = cwd;
                for (int i = 0; i < 4 && !string.IsNullOrEmpty(p); i++)
                {
                    p = Path.GetDirectoryName(p.TrimEnd('\\'));
                    if (string.IsNullOrEmpty(p)) break;
                    cands.Add(Path.Combine(p, "release", "installer", name));
                    cands.Add(Path.Combine(p, name));
                }
            }
            catch { }
            try { cands.Add(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads", name)); } catch { }
            foreach (string c in cands)
            {
                try { if (File.Exists(c)) return c; } catch { }
            }
            return "";
        }

        private static string FriendlyImageError(string err)
        {
            string e = err ?? "";
            if (e.Contains("不存在") || e.Contains("找不到") || e.Contains("未找到") || e.IndexOf("not found", StringComparison.OrdinalIgnoreCase) >= 0)
                return "找不到镜像文件，请重新选择";
            return "请重新下载安装包";
        }

        // 把工程异常翻译成白话；诊断码留给客服/工程。
        private static string TranslateWriteError(string message)
        {
            string m = message ?? "";
            if (m.Contains("工具文件") || m.Contains("位置不安全") || m.Contains("完整性无法确认") || m.Contains("摘要不符"))
                return "工具文件可能被替换，或所在位置不安全，为安全起见已停止写入；请从官方下载处重新解压整个工具包后再试。";
            if (m.Contains("管理员")) return "需要管理员权限来写入 U 盘，请允许后重试。";
            if (m.Contains("拒绝访问") || m.Contains("占用") || m.Contains("共享冲突") || m.Contains("Access") || m.Contains("(5)"))
                return "U 盘正被其他程序使用，请关闭文件窗口后重试。";
            if (m.Contains("容量") || m.Contains("太小") || m.Contains("too small") || m.Contains("不足"))
                return "U 盘容量小于安装镜像，请换一个更大的 U 盘。";
            if (m.Contains("枚举") || m.Contains("WMI") || m.Contains("U 盘已不存在") || m.Contains("已拔出"))
                return "无法读取 U 盘，请重新插拔 U 盘后重试。";
            if (m.Contains("镜像") || m.Contains("SHA") || m.Contains("校验") || m.Contains("读回"))
                return "读回校验没有通过，请先【重试】；多次失败请换一个 USB 口或换一个 U 盘。";
            return "写入未完成，请重试；多次失败请换一个 USB 口或换一个 U 盘。";
        }

        private static string ClassifyDiag(string message)
        {
            string m = message ?? "";
            // E10：工具文件可能被替换/所在位置不安全（与 Linux/macOS 诊断码表对齐）
            if (m.Contains("工具文件") || m.Contains("位置不安全") || m.Contains("完整性无法确认") || m.Contains("摘要不符")) return "E10";
            if (m.Contains("管理员")) return "E01";
            if (m.Contains("拒绝访问") || m.Contains("占用") || m.Contains("共享冲突") || m.Contains("Access") || m.Contains("(5)")) return "E02";
            if (m.Contains("容量") || m.Contains("太小") || m.Contains("too small") || m.Contains("不足")) return "E03";
            if (m.Contains("枚举") || m.Contains("WMI")) return "E04";
            if (m.Contains("镜像") || m.Contains("SHA") || m.Contains("校验") || m.Contains("读回")) return "E05";
            return "E09";
        }

        // ---------------- 状态 ----------------
        private DiskInfo GetSelectedDisk()
        {
            foreach (DiskInfo d in disks) if (d.Index == selectedIndex) return d;
            return null;
        }

        private DiskInfo GetDiskByIndex(int index)
        {
            foreach (DiskInfo d in disks) if (d.Index == index) return d;
            return null;
        }

        private bool IsDiskEligible(DiskInfo d)
        {
            if (d == null) return false;
            if (d.Size < UsbWriter.MinDiskBytes) return false;
            if (imageInfo != null && d.Size < imageInfo.Size) return false;
            return true;
        }

        private bool ButtonEnabled(int id)
        {
            switch (id)
            {
                case B_NEXT:
                    return view == VIEW_DISK && IsDiskEligible(GetSelectedDisk());
                case B_USE:
                    return view == VIEW_IMAGE && imageInfo != null && !validating;
                case B_BROWSE: return !validating;
                case B_REFRESH: return !scanning;
                case B_CANCEL: return view == VIEW_CONFIRM;
                case B_START: return view == VIEW_CONFIRM;
                default: return true;
            }
        }

        private int StepOf(int v)
        {
            if (v == VIEW_DISK) return 0;
            if (v == VIEW_IMAGE) return 1;
            if (v == VIEW_DONE) return 3;
            return 2;
        }

        private void Fail(string message, string diag)
        {
            failMessage = message;
            failDiag = diag;
            diagSaved = "";
            view = VIEW_FAILED;
            Invalidate();
        }

        // 整条路径逐级检查：任何一级是 junction / 符号链接（重解析点）即返回 true；查不到（尚未创建）的级跳过；
        // 其它查询异常一律按 true（fail-closed）。
        private static bool HasReparsePointInChain(string path)
        {
            try
            {
                string full = Path.GetFullPath(path);
                while (!string.IsNullOrEmpty(full))
                {
                    try
                    {
                        if ((File.GetAttributes(full) & FileAttributes.ReparsePoint) != 0) return true;
                    }
                    catch (FileNotFoundException) { }
                    catch (DirectoryNotFoundException) { }
                    string parent = Path.GetDirectoryName(full);
                    if (string.IsNullOrEmpty(parent) || parent == full) break;
                    full = parent;
                }
                return false;
            }
            catch { return true; }
        }

        // 保存诊断摘要到 %LOCALAPPDATA%\ShuyuanUsbMaker\diag\（用户主动点击才写，不上传）
        // 加固（D1056）：本程序常以管理员身份运行，而 %LOCALAPPDATA% 是普通用户可写目录——
        //   ① 写前逐级拒绝 junction/符号链接（含诊断目录本身），被重定向即拒绝并给白话提示；
        //   ② 文件用 FileMode.CreateNew（已存在或同名链接直接失败）创建，撞名换 -2…-200，不跟随、不覆盖。
        private void SaveDiag()
        {
            try
            {
                string baseDir = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
                string appDir = Path.Combine(baseDir, "ShuyuanUsbMaker");
                string dir = Path.Combine(appDir, "diag");
                if (HasReparsePointInChain(baseDir) || HasReparsePointInChain(appDir) || HasReparsePointInChain(dir))
                {
                    diagSaved = "保存失败：诊断目录经过符号链接或联接点，已拒绝写入";
                    Invalidate();
                    return;
                }
                Directory.CreateDirectory(dir);
                if (HasReparsePointInChain(dir))
                {
                    diagSaved = "保存失败：诊断目录经过符号链接或联接点，已拒绝写入";
                    Invalidate();
                    return;
                }
                StringBuilder sb = new StringBuilder();
                sb.AppendLine("枢元启动盘制作 · 铸简台 诊断摘要");
                sb.AppendLine("时间: " + DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss"));
                sb.AppendLine("程序版本: " + Program.AppVersion);
                sb.AppendLine("诊断码: " + failDiag);
                sb.AppendLine("白话原因: " + failMessage);
                DiskInfo d = GetSelectedDisk();
                if (d != null) sb.AppendLine("U 盘: #" + d.Index + " " + d.Model + " " + d.Size + " bytes" + (string.IsNullOrEmpty(d.Letters) ? "" : " (" + d.Letters + ")"));
                else sb.AppendLine("U 盘: -");
                sb.AppendLine("镜像: " + (imagePath.Length > 0 ? imagePath : "-"));
                if (imageInfo != null) sb.AppendLine("镜像信息: " + imageInfo.Size + " bytes / sha256 " + imageInfo.Sha256);
                sb.AppendLine("写入进度: " + progress + " / 200");
                string stamp = DateTime.Now.ToString("yyyyMMdd-HHmmss");
                string file = null;
                IOException lastIo = null;
                for (int n = 1; n <= 200 && file == null; n++)
                {
                    string cand = Path.Combine(dir, n == 1 ? "zhuojian-" + stamp + ".txt" : "zhuojian-" + stamp + "-" + n + ".txt");
                    try
                    {
                        using (FileStream fs = new FileStream(cand, FileMode.CreateNew, FileAccess.Write, FileShare.None))
                        using (StreamWriter sw = new StreamWriter(fs, new UTF8Encoding(false)))
                        {
                            sw.Write(sb.ToString());
                        }
                        file = cand;
                    }
                    catch (IOException ex)
                    {
                        lastIo = ex;
                    }
                    catch (UnauthorizedAccessException ex)
                    {
                        // 同名位置被做成目录/junction（CreateNew 对目录报拒绝访问）→ 换下一个候选名。
                        lastIo = new IOException(ex.Message, ex);
                    }
                }
                if (file == null) throw (lastIo != null ? lastIo : new IOException("没有可用的诊断文件名"));
                diagSaved = file;
            }
            catch (Exception ex)
            {
                diagSaved = "保存失败：" + ex.Message;
            }
            Invalidate();
        }

        // ---------------- 后台动作 ----------------
        private void ScanDisks()
        {
            if (previewMode || scanning || writing) return;
            scanning = true;
            diskError = "";
            Invalidate();
            scanWorker.RunWorkerAsync();
        }

        private void StartValidate()
        {
            if (previewMode || validating || writing) return;
            if (string.IsNullOrEmpty(imagePath)) return;
            validating = true;
            imageInfo = null;
            imageError = "";
            Invalidate();
            validateWorker.RunWorkerAsync(imagePath);
        }

        private void StartWrite()
        {
            if (previewMode || writing) return;
            DiskInfo d = GetSelectedDisk();
            if (d == null || imageInfo == null || !IsDiskEligible(d)) return;
            if (!Program.IsAdministrator()) { Fail("需要管理员权限来写入 U 盘，请允许后重试。", "E01"); return; }
            if (d.Size < imageInfo.Size) { Fail("U 盘容量小于安装镜像，请换一个更大的 U 盘。", "E03"); return; }
            WriteJob job = new WriteJob();
            job.ImagePath = imagePath;
            job.ImageSize = imageInfo.Size;
            job.ExpectedSha256 = imageInfo.Sha256;
            job.DiskIndex = d.Index;
            job.ExpectedDiskSize = d.Size;
            job.ExpectedSerialNumber = d.SerialNumber;
            job.ExpectedPnpDeviceId = d.PnpDeviceId;
            job.VerifyAfter = true;        // 写后读回校验：小白流程里强制开启
            job.UpdateProperties = true;
            job.Worker = writeWorker;
            writing = true;
            progress = 0;
            failMessage = "";
            failDiag = "";
            diagSaved = "";
            view = VIEW_MAKING;
            Invalidate();
            writeWorker.RunWorkerAsync(job);
        }

        private void HandleButton(int id)
        {
            if (writing) return;
            switch (id)
            {
                case B_REFRESH:
                    ScanDisks();
                    break;
                case B_NEXT:
                    if (view == VIEW_DISK)
                    {
                        view = VIEW_IMAGE;
                        if (imagePath.Length == 0) imagePath = FindDefaultImage();
                        if (imagePath.Length > 0 && imageInfo == null && !validating) StartValidate();
                        Invalidate();
                    }
                    break;
                case B_USE:
                    if (view == VIEW_IMAGE && imageInfo != null && !validating)
                    {
                        view = VIEW_CONFIRM;
                        Invalidate();
                    }
                    break;
                case B_BROWSE:
                {
                    using (OpenFileDialog dlg = new OpenFileDialog())
                    {
                        dlg.Title = "选择安装镜像";
                        dlg.Filter = "安装镜像 (*.img)|*.img|所有文件 (*.*)|*.*";
                        try { if (imagePath.Length > 0) dlg.InitialDirectory = Path.GetDirectoryName(imagePath); } catch { }
                        if (dlg.ShowDialog(this) == DialogResult.OK)
                        {
                            imagePath = dlg.FileName;
                            imageInfo = null;
                            imageError = "";
                            StartValidate();
                        }
                    }
                    break;
                }
                case B_CANCEL:
                    view = VIEW_IMAGE;
                    Invalidate();
                    break;
                case B_START:
                    StartWrite();
                    break;
                case B_RETRY:
                    view = VIEW_CONFIRM;
                    failMessage = "";
                    failDiag = "";
                    diagSaved = "";
                    Invalidate();
                    break;
                case B_SWAP:
                    view = VIEW_DISK;
                    selectedIndex = -1;
                    progress = 0;
                    diagSaved = "";
                    ScanDisks();
                    Invalidate();
                    break;
                case B_SAVE:
                    SaveDiag();
                    break;
                case B_EXIT:
                case B_DONE:
                    Close();
                    break;
                case B_AGAIN:
                    view = VIEW_DISK;
                    selectedIndex = -1;
                    progress = 0;
                    failMessage = "";
                    failDiag = "";
                    diagSaved = "";
                    ScanDisks();
                    Invalidate();
                    break;
            }
        }

        // ---------------- 事件 ----------------
        protected override void OnShown(EventArgs e)
        {
            base.OnShown(e);
            if (previewMode) return;
            taijiTimer.Start();
            if (imagePath.Length > 0) StartValidate();
            ScanDisks();
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (writing && !previewMode) { e.Cancel = true; return; }   // 写入中不允许关闭
            base.OnFormClosing(e);
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            base.OnMouseMove(e);
            int hb = -1, hc = -1;
            for (int i = 0; i < buttons.Count; i++) if (buttons[i].Rect.Contains(e.Location)) hb = buttons[i].Id;
            if (view == VIEW_DISK)
                for (int i = 0; i < cardRects.Count && i < cardDiskIds.Count; i++)
                    if (cardRects[i].Contains(e.Location)) hc = cardDiskIds[i];
            if (hb != hoverBtn || hc != hoverCard)
            {
                hoverBtn = hb; hoverCard = hc;
                Invalidate();
            }
            bool hand = hb >= 0 && ButtonEnabled(hb);
            if (hc >= 0 && IsDiskEligible(GetDiskByIndex(hc)) && hc != selectedIndex) hand = true;
            Cursor = hand ? Cursors.Hand : Cursors.Default;
        }

        protected override void OnMouseLeave(EventArgs e)
        {
            base.OnMouseLeave(e);
            if (hoverBtn != -1 || hoverCard != -1) { hoverBtn = -1; hoverCard = -1; Invalidate(); }
        }

        protected override void OnMouseClick(MouseEventArgs e)
        {
            base.OnMouseClick(e);
            if (writing) return;
            for (int i = 0; i < buttons.Count; i++)
            {
                if (buttons[i].Rect.Contains(e.Location))
                {
                    if (ButtonEnabled(buttons[i].Id)) HandleButton(buttons[i].Id);
                    return;
                }
            }
            if (view == VIEW_DISK && !scanning && diskError.Length == 0)
            {
                for (int i = 0; i < cardRects.Count && i < cardDiskIds.Count; i++)
                {
                    if (cardRects[i].Contains(e.Location))
                    {
                        DiskInfo clicked = GetDiskByIndex(cardDiskIds[i]);
                        if (clicked != null && IsDiskEligible(clicked)) { selectedIndex = clicked.Index; Invalidate(); }
                        break;
                    }
                }
            }
        }

        protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
        {
            if (keyData == Keys.Escape)
            {
                // 与 Linux/macOS 弹窗同口径：确认幕 Esc/回车 =【止 · 取消】回验卷幕；幕一/幕二 Esc = 安全退出（关窗不写盘）
                if (view == VIEW_CONFIRM) { view = VIEW_IMAGE; Invalidate(); }
                else if (view == VIEW_DISK || view == VIEW_IMAGE) Close();
                return true;
            }
            if (keyData == Keys.Enter)
            {
                // 朱砂确认幕：回车 = 【止 · 取消】；要开始必须鼠标点【准 · 开始制作】。
                if (view == VIEW_CONFIRM) { view = VIEW_IMAGE; Invalidate(); }
                else if (view == VIEW_DISK) { if (ButtonEnabled(B_NEXT)) HandleButton(B_NEXT); }
                else if (view == VIEW_IMAGE) { if (ButtonEnabled(B_USE)) HandleButton(B_USE); }
                else if (view == VIEW_DONE) Close();
                // 失败页默认焦点在【安全退出】（与 macOS 失败页默认预选【安全退出】同口径）：回车即安全退出
                else if (view == VIEW_FAILED) Close();
                return true;
            }
            return base.ProcessCmdKey(ref msg, keyData);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            DrawScene(e.Graphics, ClientSize.Width, ClientSize.Height, previewMode);
            base.OnPaint(e);
        }

        protected override void OnResize(EventArgs e)
        {
            base.OnResize(e);
            Invalidate();
        }

        // ---------------- 绘制 ----------------
        private static GraphicsPath RoundRectPath(RectangleF r, float rad)
        {
            GraphicsPath p = new GraphicsPath();
            float d = rad * 2f;
            if (d > r.Width) d = r.Width;
            if (d > r.Height) d = r.Height;
            if (d <= 0) { p.AddRectangle(r); return p; }
            p.AddArc(r.X, r.Y, d, d, 180, 90);
            p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            p.CloseFigure();
            return p;
        }

        private static void FillRound(Graphics g, RectangleF r, float rad, Color c)
        {
            using (GraphicsPath p = RoundRectPath(r, rad))
            using (SolidBrush b = new SolidBrush(c))
                g.FillPath(b, p);
        }

        private static void StrokeRound(Graphics g, RectangleF r, float rad, Color c, float width)
        {
            using (GraphicsPath p = RoundRectPath(r, rad))
            using (Pen pen = new Pen(c, width))
                g.DrawPath(pen, p);
        }

        private static void DrawText(Graphics g, string s, Font f, Color c, float x, float y)
        {
            using (SolidBrush b = new SolidBrush(c)) g.DrawString(s, f, b, x, y);
        }

        private static void DrawTextIn(Graphics g, string s, Font f, Color c, RectangleF r, StringAlignment align, StringAlignment line)
        {
            using (StringFormat sf = new StringFormat())
            using (SolidBrush b = new SolidBrush(c))
            {
                sf.Alignment = align;
                sf.LineAlignment = line;
                g.DrawString(s, f, b, r, sf);
            }
        }

        private static void DrawTextCenter(Graphics g, string s, Font f, Color c, RectangleF r)
        {
            DrawTextIn(g, s, f, c, r, StringAlignment.Center, StringAlignment.Center);
        }

        private static void DrawTextRight(Graphics g, string s, Font f, Color c, RectangleF r)
        {
            DrawTextIn(g, s, f, c, r, StringAlignment.Far, StringAlignment.Center);
        }

        private void DrawScene(Graphics g, int w, int h, bool preview)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
            g.Clear(ColBg);
            using (SolidBrush b = new SolidBrush(Color.FromArgb(16, 14, 46, 48))) g.FillEllipse(b, -140, -170, 430, 430);
            using (SolidBrush b = new SolidBrush(Color.FromArgb(14, 10, 52, 50))) g.FillEllipse(b, w - 380, h - 300, 470, 470);

            DrawHeader(g, w, StepOf(view));

            cardRects = new List<Rectangle>();
            cardDiskIds = new List<int>();
            if (view == VIEW_DISK) DrawDiskView(g, w, h);
            else if (view == VIEW_IMAGE) DrawImageView(g, w, h);
            else if (view == VIEW_CONFIRM) DrawConfirmView(g, w, h);
            else if (view == VIEW_MAKING) DrawMakingView(g, w, h);
            else if (view == VIEW_FAILED) DrawFailedView(g, w, h);
            else if (view == VIEW_DONE) DrawDoneView(g, w, h);

            buttons = BuildButtons(w, h);
            for (int i = 0; i < buttons.Count; i++)
            {
                YingshiButton b = buttons[i];
                bool hover = !preview && hoverBtn == b.Id;
                // 默认焦点描边：确认幕【止 · 取消】；失败页【安全退出】（与 macOS 失败页默认预选【安全退出】同口径）
                bool focused = (view == VIEW_CONFIRM && b.Id == B_CANCEL) || (view == VIEW_FAILED && b.Id == B_EXIT);
                DrawButton(g, b, hover, focused);
            }

            // footer
            using (Pen p = new Pen(Color.FromArgb(70, 216, 181, 106), 1f)) g.DrawLine(p, 40, h - 84, w - 40, h - 84);
            DrawText(g, "古典叙事 · 现代工程", F(11, false), ColDim, 40, h - 36);
        }

        private void DrawHeader(Graphics g, int w, int step)
        {
            RectangleF seal = new RectangleF(40, 20, 46, 46);
            FillRound(g, seal, 10, Color.FromArgb(164, 58, 44));
            StrokeRound(g, seal, 10, ColPaleGold, 1.5f);
            DrawTextCenter(g, "枢元", F(17, true), Color.FromArgb(248, 236, 213), new RectangleF(40, 18, 46, 46));
            // 与窗口标题、Linux/macOS 弹窗标题（ZJ_TITLE='枢元启动盘制作 · 铸简台'）同一词序
            DrawText(g, "枢元启动盘制作 · 铸简台", F(19, true), ColGold, 100, 24);
            DrawText(g, "为枢元营室铸造一枚启动玉简", F(12, false), ColMuted, 100, 50);

            string[] names = { "选玉", "验卷", "铭刻", "封验" };
            int x0 = w - 40 - 4 * 76;
            for (int i = 0; i < 4; i++)
            {
                bool cur = i == step, done = i < step;
                RectangleF c = new RectangleF(x0 + i * 76, 32, 24, 24);
                if (cur)
                {
                    FillRound(g, c, 12, ColGold);
                    DrawTextCenter(g, (i + 1).ToString(), F(13, true), Color.FromArgb(20, 30, 30), c);
                }
                else
                {
                    using (Pen p = new Pen(done ? ColGold : Color.FromArgb(86, 104, 102), 1.5f))
                        g.DrawEllipse(p, c);
                    DrawTextCenter(g, (i + 1).ToString(), F(12, false), done ? ColGold : ColMuted, c);
                }
                Color tc = cur ? ColPaleGold : (done ? ColGold : ColMuted);
                DrawTextIn(g, names[i], F(13, cur), tc, new RectangleF(x0 + i * 76 + 28, 32, 44, 24), StringAlignment.Near, StringAlignment.Center);
            }
            using (Pen p = new Pen(Color.FromArgb(90, 216, 181, 106), 1f)) g.DrawLine(p, 40, 84, w - 40, 84);
        }

        private void DrawTitle(Graphics g, string title, string sub)
        {
            DrawText(g, title, F(30, true), ColJade, 38, 100);
            if (!string.IsNullOrEmpty(sub)) DrawText(g, sub, F(14, false), ColMuted, 40, 146);
        }

        // 第一步 · 选择 U 盘（选玉）——与 Linux（zenity radiolist）/ macOS（choose from list）同口径：
        // 只列可用的 USB 整盘（型号 + 容量，含序列号）；不显示盘符、不显示系统盘/非 U 盘（它们已被自动排除）；
        // 只有一只可用 U 盘时自动选中，多只时必须由用户亲自点选。
        private void DrawDiskView(Graphics g, int w, int h)
        {
            DrawTitle(g, "第一步 · 选择 U 盘（选玉）", "请选择要制作成启动盘的那只 U 盘。");
            int y = 186;
            if (scanning)
            {
                DrawText(g, "正在查找可用的 U 盘…", F(17, false), ColMuted, 40, y + 20);
                return;
            }
            if (diskError.Length > 0)
            {
                DrawText(g, diskError, F(15, false), ColCinnabar, 40, y + 4);
                using (SolidBrush b = new SolidBrush(ColMuted))
                    g.DrawString("请重新插拔 U 盘后点【刷新】。", F(14, false), b, 40, y + 34);
                return;
            }
            if (disks.Count == 0)
            {
                DrawText(g, "未发现可用的 U 盘。", F(19, false), ColJade, 40, y + 12);
                DrawText(g, "请插入 U 盘后点【刷新】。", F(15, false), ColJadeDim, 40, y + 50);
                DrawText(g, "（系统盘和其他非 U 盘设备已自动排除：不会显示，也不会被写入。）", F(13, false), ColMuted, 40, y + 84);
                return;
            }
            foreach (DiskInfo d in disks)
            {
                if (y + 76 > h - 100) break;
                bool sel = d.Index == selectedIndex;
                bool eligible = IsDiskEligible(d);
                Rectangle r = new Rectangle(40, y, w - 80, 76);
                if (!eligible)
                {
                    FillRound(g, r, 12, Color.FromArgb(20, 32, 35));
                    StrokeRound(g, r, 12, Color.FromArgb(58, 76, 74), 1f);
                    DrawText(g, d.Model, F(17, false), ColDim, 62, y + 14);
                    DrawText(g, "约 " + FormatGb(d.Size) + (imageInfo != null && d.Size < imageInfo.Size ? " · 小于安装镜像" : " · 容量偏小"), F(12, false), ColDim, 62, y + 44);
                    DrawTextRight(g, "容量不足 · 不可选", F(13, false), ColDim, new RectangleF(r.X, r.Y, r.Width - 24, r.Height));
                }
                else
                {
                    cardRects.Add(r);
                    cardDiskIds.Add(d.Index);
                    bool hover = hoverCard == d.Index;
                    FillRound(g, r, 12, sel ? Color.FromArgb(26, 70, 67) : (hover ? Color.FromArgb(22, 60, 62) : Color.FromArgb(18, 50, 53)));
                    StrokeRound(g, r, 12, sel ? ColGold : (hover ? ColPaleGold : Color.FromArgb(88, 118, 112)), sel ? 2f : 1f);
                    DrawText(g, d.Model, F(18, true), sel ? ColJade : ColJadeDim, 62, y + 12);
                    string sub = "约 " + FormatGb(d.Size);
                    if (!string.IsNullOrEmpty(d.SerialNumber)) sub += " · 序列号 " + d.SerialNumber;
                    DrawText(g, sub, F(13, false), ColMuted, 62, y + 44);
                    DrawTextRight(g, sel ? "已选择" : "点击选择", F(14, sel), sel ? ColPaleGold : ColMuted, new RectangleF(r.X, r.Y, r.Width - 24, r.Height));
                }
                y += 88;
            }
        }

        // 第二步 · 选择安装镜像（验卷）——与 Linux/macOS 同口径：
        // 通过：「第二步 · 选择安装镜像（验卷）」+「已找到安装镜像：<文件名>（约 X）」+「镜像检查通过，可以用于制作启动盘。」
        // 损坏：「第二步 · 选择安装镜像（验卷）」+「这个安装镜像不完整或已损坏。请重新下载安装包，或选择另一个镜像文件。」+「（文件：<文件名>）」
        private void DrawImageView(Graphics g, int w, int h)
        {
            string sub;
            if (validating) sub = "正在核对安装镜像，请稍候…";
            else if (imageInfo != null) sub = "";
            else if (imageError.Length > 0) sub = "这个安装镜像不完整或已损坏。";
            else if (imagePath.Length > 0) sub = "正在等待镜像校验。";
            else sub = "请选择枢元 OS 安装镜像（shuyuan-install-usb.img）。";
            DrawTitle(g, "第二步 · 选择安装镜像（验卷）", sub);

            int y = 186;
            Rectangle card = new Rectangle(40, y, w - 80, 124);
            FillRound(g, card, 12, Color.FromArgb(18, 50, 53));
            StrokeRound(g, card, 12, Color.FromArgb(88, 118, 112), 1f);
            if (imagePath.Length == 0)
            {
                DrawText(g, "尚未选择安装镜像", F(19, true), ColJade, 62, y + 16);
                DrawText(g, "请点【选择其他镜像…】，选择 shuyuan-install-usb.img。", F(14, false), ColMuted, 62, y + 56);
            }
            else
            {
                string name = Path.GetFileName(imagePath);
                if (imageError.Length > 0 && imageInfo == null && !validating)
                {
                    DrawText(g, "（文件：" + name + "）", F(19, true), ColJade, 62, y + 20);
                    DrawText(g, "请重新下载安装包，或选择另一个镜像文件。", F(15, false), Color.FromArgb(232, 132, 112), 62, y + 64);
                }
                else
                {
                    DrawText(g, "已找到安装镜像：", F(14, false), ColMuted, 62, y + 14);
                    DrawText(g, imageInfo != null ? (name + "（约 " + FormatGb(imageInfo.Size) + "）") : name, F(21, true), ColJade, 62, y + 40);
                    string status; Color sc;
                    if (validating) { status = "正在校验安装镜像…"; sc = ColGold; }
                    else if (imageInfo != null) { status = "镜像检查通过，可以用于制作启动盘。"; sc = ColOk; }
                    else { status = "等待校验"; sc = ColMuted; }
                    DrawText(g, status, F(15, true), sc, 62, y + 88);
                }
            }
        }

        // 第三步 · 开始制作（铭刻）——朱砂警示文案与 Linux/macOS 同口径；Windows 常驻窗口多一行键盘说明（回车/Esc = 止）。
        private void DrawConfirmView(Graphics g, int w, int h)
        {
            DrawTitle(g, "第三步 · 开始制作（铭刻）", "");
            int x0 = 40, y0 = 186, ww = w - 80, hh = 296;
            RectangleF r = new RectangleF(x0, y0, ww, hh);
            FillRound(g, r, 14, Color.FromArgb(27, 22, 21));
            StrokeRound(g, r, 14, ColCinnabar, 2f);
            DrawText(g, "将清空这只 U 盘的全部数据，而且无法恢复：", F(26, true), Color.FromArgb(244, 216, 196), x0 + 30, y0 + 22);

            DiskInfo d = GetSelectedDisk();
            string diskLine = "  U 盘：" + (d != null ? (d.Model + "（约 " + FormatGb(d.Size) + "）") : "-");
            string imgLine = "  镜像：" + Path.GetFileName(imagePath) + (imageInfo != null ? "（约 " + FormatGb(imageInfo.Size) + "）" : "");
            DrawText(g, diskLine, F(17, false), ColJade, x0 + 30, y0 + 84);
            DrawText(g, imgLine, F(17, false), ColJade, x0 + 30, y0 + 118);
            DrawText(g, "点【止 · 取消】不会写入任何数据。确定开始制作吗？", F(17, false), ColJadeDim, x0 + 30, y0 + 158);
            using (Pen p = new Pen(Color.FromArgb(80, 193, 74, 54), 1f)) g.DrawLine(p, x0 + 30, y0 + 204, x0 + ww - 30, y0 + 204);
            DrawText(g, "默认选中【止 · 取消】；回车或 Esc 等同【止 · 取消】，不会因为误触而清空 U 盘。", F(14, true), ColPaleGold, x0 + 30, y0 + 220);
            DrawText(g, "要开始制作，请用鼠标点击【准 · 开始制作】。", F(13, false), ColMuted, x0 + 30, y0 + 250);
        }

        private void DrawMakingView(Graphics g, int w, int h)
        {
            DrawTitle(g, "正在制作启动盘", "铭刻 · 正在写入并校验，通常需要几分钟。");
            DrawTaiji(g, w / 2f, 206f, 25f, taijiAngle);
            int bw = 520, bh = 20;
            int bx = (w - bw) / 2, by = 290;
            bool verify = progress > 100;
            int pct = verify ? Math.Min(100, progress - 100) : Math.Max(0, Math.Min(100, progress));
            string label = verify ? ("正在读回校验…  " + pct + "%") : ("正在写入…  " + pct + "%");
            DrawTextCenter(g, label, F(21, true), ColJade, new RectangleF(0, 236, w, 40));
            FillRound(g, new RectangleF(bx, by, bw, bh), bh / 2f, Color.FromArgb(28, 52, 53));
            int fw = Math.Max(bh, bw * pct / 100);
            if (pct > 0) FillRound(g, new RectangleF(bx, by, fw, bh), bh / 2f, ColGold);
            StrokeRound(g, new RectangleF(bx, by, bw, bh), bh / 2f, Color.FromArgb(181, 143, 78), 1f);
            DrawTextCenter(g, verify ? "写入已完成，正在核对 U 盘内容" : "正在把安装镜像写到 U 盘", F(14, false), ColJadeDim, new RectangleF(0, 326, w, 26));
            DrawTextCenter(g, "请勿拔出 U 盘，也不要关闭本窗口……", F(16, true), Color.FromArgb(244, 216, 196), new RectangleF(0, 386, w, 30));
            DrawTextCenter(g, "写完后会自动读回校验，请耐心等待。", F(13, false), ColMuted, new RectangleF(0, 424, w, 24));
        }

        // 太极微动图：白（鎏金）底 + 左侧阴鱼 + 两枚鱼眼，按 angle 旋转（双缓冲由窗体样式保证）
        private static void DrawTaiji(Graphics g, float cx, float cy, float r, int angle)
        {
            using (SolidBrush dark = new SolidBrush(Color.FromArgb(18, 44, 46)))
            using (SolidBrush light = new SolidBrush(ColGold))
            using (Pen ring = new Pen(Color.FromArgb(214, 200, 160), 1.6f))
            {
                GraphicsState st = g.Save();
                g.TranslateTransform(cx, cy);
                g.RotateTransform(angle);
                g.FillEllipse(light, -r, -r, 2f * r, 2f * r);
                g.FillPie(dark, -r, -r, 2f * r, 2f * r, 90f, 180f);          // 左半阴鱼
                g.FillEllipse(dark, -r / 2f, -r, r, r);                       // 上侧阴入阳
                g.FillEllipse(light, -r / 2f, 0f, r, r);                      // 下侧阳入阴
                g.FillEllipse(light, -r / 6f, -r * 2f / 3f, r / 3f, r / 3f);  // 上鱼眼（阳）
                g.FillEllipse(dark, -r / 6f, r / 3f, r / 3f, r / 3f);         // 下鱼眼（阴）
                g.DrawEllipse(ring, -r, -r, 2f * r, 2f * r);
                g.Restore(st);
            }
        }

        private void DrawFailedView(Graphics g, int w, int h)
        {
            DrawTitle(g, "未能完成制作", "铭刻 · 出了点问题");
            int cx = w / 2;
            int r = 44;
            RectangleF disc = new RectangleF(cx - r, 186, r * 2, r * 2);
            FillRound(g, disc, 16, Color.FromArgb(60, 26, 22));
            StrokeRound(g, disc, 16, ColCinnabar, 2f);
            DrawTextCenter(g, "未", F(46, true), Color.FromArgb(240, 190, 170), new RectangleF(cx - r, 182, r * 2, r * 2));
            DrawTextCenter(g, failMessage, F(19, false), ColJade, new RectangleF(80, 304, w - 160, 80));
            DrawTextCenter(g, "诊断码：" + failDiag + "（可交客服查看）", F(12, false), ColMuted, new RectangleF(0, 404, w, 24));
            DrawTextCenter(g, "可按下面几个按钮处理；不确定时点【安全退出】不会改动系统。", F(13, false), ColMuted, new RectangleF(0, 430, w, 24));
            if (diagSaved.Length > 0)
                DrawTextCenter(g, "诊断信息已保存：" + diagSaved, F(12, false), ColOk, new RectangleF(30, 458, w - 60, 24));
        }

        // 第四步 · 制作完成（封验）——文案与 Linux/macOS 同口径。
        private void DrawDoneView(Graphics g, int w, int h)
        {
            DrawTitle(g, "第四步 · 制作完成（封验）", "启动盘已就绪，请拔出 U 盘。");
            int cx = w / 2;
            int r = 46;
            RectangleF seal = new RectangleF(cx - r, 196, r * 2, r * 2);
            FillRound(g, seal, 16, Color.FromArgb(164, 58, 44));
            StrokeRound(g, seal, 16, ColPaleGold, 2f);
            DrawTextCenter(g, "准", F(48, true), Color.FromArgb(248, 236, 213), new RectangleF(cx - r, 192, r * 2, r * 2));
            DrawTextCenter(g, "下一步：把 U 盘插到 3A6000 上，开机时选择从 U 盘启动，就能进入枢元安装程序。", F(16, false), ColJadeDim, new RectangleF(0, 336, w, 30));
            DrawTextCenter(g, "（若主板设置里开着“安全启动”，请先把它关掉。）", F(14, false), ColMuted, new RectangleF(0, 374, w, 26));
        }

        private List<YingshiButton> BuildButtons(int w, int h)
        {
            List<int> ids = new List<int>();
            List<string> texts = new List<string>();
            List<bool> prim = new List<bool>();
            if (view == VIEW_DISK)
            {
                ids.Add(B_EXIT); texts.Add("安全退出"); prim.Add(false);
                ids.Add(B_REFRESH); texts.Add("刷新"); prim.Add(false);
                ids.Add(B_NEXT); texts.Add("下一步 · 选好了"); prim.Add(true);
            }
            else if (view == VIEW_IMAGE)
            {
                ids.Add(B_EXIT); texts.Add("安全退出"); prim.Add(false);
                ids.Add(B_BROWSE); texts.Add("选择其他镜像…"); prim.Add(false);
                ids.Add(B_USE); texts.Add("用这个镜像"); prim.Add(true);
            }
            else if (view == VIEW_CONFIRM)
            {
                ids.Add(B_CANCEL); texts.Add("止 · 取消"); prim.Add(false);
                ids.Add(B_START); texts.Add("准 · 开始制作"); prim.Add(true);
            }
            else if (view == VIEW_FAILED)
            {
                ids.Add(B_EXIT); texts.Add("安全退出"); prim.Add(false);
                ids.Add(B_SWAP); texts.Add("换一个 U 盘"); prim.Add(false);
                ids.Add(B_SAVE); texts.Add("保存诊断"); prim.Add(false);
                ids.Add(B_RETRY); texts.Add("重试"); prim.Add(true);
            }
            else if (view == VIEW_DONE)
            {
                ids.Add(B_AGAIN); texts.Add("再做一个"); prim.Add(false);
                ids.Add(B_DONE); texts.Add("完成"); prim.Add(true);
            }
            List<YingshiButton> list = new List<YingshiButton>();
            int top = h - 62, bh = 42;
            int right = w - 40;
            for (int i = ids.Count - 1; i >= 0; i--)
            {
                int tw = TextRenderer.MeasureText(texts[i], F(15, prim[i])).Width;
                int bw = Math.Max(96, tw + 42);
                YingshiButton b = new YingshiButton();
                b.Id = ids[i]; b.Text = texts[i]; b.Primary = prim[i];
                b.Rect = new Rectangle(right - bw, top, bw, bh);
                list.Insert(0, b);
                right -= bw + 14;
            }
            return list;
        }

        private void DrawButton(Graphics g, YingshiButton b, bool hover, bool focused)
        {
            Rectangle r = b.Rect;
            bool en = ButtonEnabled(b.Id);
            Color textColor;
            if (b.Primary)
            {
                Color fill = en ? (hover ? Color.FromArgb(232, 194, 120) : ColGold) : Color.FromArgb(84, 80, 66);
                FillRound(g, r, 10, fill);
                if (focused) StrokeRound(g, r, 10, ColPaleGold, 2.5f);
                textColor = en ? Color.FromArgb(20, 30, 30) : Color.FromArgb(140, 136, 120);
            }
            else
            {
                FillRound(g, r, 10, hover && en ? Color.FromArgb(22, 58, 60) : Color.FromArgb(14, 44, 47));
                StrokeRound(g, r, 10, en ? (focused ? ColPaleGold : ColGold) : Color.FromArgb(70, 82, 80), focused ? 2.5f : 1f);
                textColor = en ? ColGold : Color.FromArgb(110, 122, 118);
            }
            DrawTextCenter(g, b.Text, F(15, b.Primary), textColor, r);
        }

        // ---------------- 离屏预览（CI/人工核图用，不需要管理员） ----------------
        // v2.3.1 起与 Linux/macOS 同口径：选盘幕只列 2 只可用 U 盘、多盘不预选（都显示「点击选择」），
        // 不再有盘符与系统盘/非 U 盘锁定卡；其余各幕文案见对应 Draw*View。
        internal static int RunPreview(string outDir)
        {
            try { Directory.CreateDirectory(outDir); } catch { }
            YingshiForm f = new YingshiForm("");
            f.previewMode = true;
            DiskInfo a = new DiskInfo(); a.Index = 1; a.Model = "SanDisk Ultra USB 3.0"; a.Size = 30000000000L; a.Letters = "E:"; a.SerialNumber = "4C530001231215116395"; a.InterfaceType = "USB";
            DiskInfo b2 = new DiskInfo(); b2.Index = 2; b2.Model = "Kingston DataTraveler 3.0"; b2.Size = 15000000000L; b2.Letters = "F:"; b2.SerialNumber = "E0D55EA5740DF291"; b2.InterfaceType = "USB";
            f.disks = new List<DiskInfo>(new DiskInfo[] { a, b2 });
            f.selectedIndex = -1;
            f.imagePath = @"C:\Users\demo\Downloads\shuyuan-install-usb.img";
            ImageInfo info = new ImageInfo();
            info.Path = f.imagePath; info.Size = 2949661184L; info.Sha256 = new string('a', 64); info.HasSidecar = true; info.TotalSectors = 5761056;
            string[] names = { "01-select-disk.png", "02-verify-image.png", "03-verify-image-bad.png", "04-make-confirm.png", "05-making.png", "06-done.png", "07-failed.png", "08-failed-diag-saved.png" };
            for (int shot = 0; shot < names.Length; shot++)
            {
                f.imageInfo = info; f.imageError = ""; f.progress = 0; f.failMessage = ""; f.failDiag = ""; f.diagSaved = ""; f.selectedIndex = 1; f.taijiAngle = 24;
                f.hoverBtn = -1; f.hoverCard = -1;
                if (shot == 0) { f.view = VIEW_DISK; f.imageInfo = null; f.selectedIndex = -1; }
                else if (shot == 1) f.view = VIEW_IMAGE;
                else if (shot == 2) { f.view = VIEW_IMAGE; f.imageInfo = null; f.imageError = "请重新下载安装包"; }
                else if (shot == 3) f.view = VIEW_CONFIRM;
                else if (shot == 4) { f.view = VIEW_MAKING; f.progress = 62; }
                else if (shot == 5) { f.view = VIEW_DONE; f.progress = 200; }
                else if (shot == 6) { f.view = VIEW_FAILED; f.failMessage = "U 盘正被其他程序使用，请关闭文件窗口后重试。"; f.failDiag = "E02"; }
                else if (shot == 7) { f.view = VIEW_FAILED; f.failMessage = "读回校验没有通过，请先【重试】；多次失败请换一个 USB 口或换一个 U 盘。"; f.failDiag = "E05"; f.diagSaved = @"C:\Users\demo\AppData\Local\ShuyuanUsbMaker\diag\zhuojian-20261225-233000.txt"; }
                using (Bitmap bmp = new Bitmap(980, 660))
                using (Graphics gg = Graphics.FromImage(bmp))
                {
                    f.DrawScene(gg, 980, 660, true);
                    bmp.Save(Path.Combine(outDir, names[shot]), System.Drawing.Imaging.ImageFormat.Png);
                }
            }
            try { File.WriteAllText(Path.Combine(outDir, "preview.txt"), "zhuojian preview ok\r\n"); } catch { }
            return 0;
        }
    }

    internal static class Program
    {
        internal const string AppVersion = "2.3.1";

        internal static bool IsAdministrator()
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

        // CR-037（D1064）：运行期间钉住自身 exe 的只读句柄（FileShare.Read：不共享 Delete/Write）——UAC 确认框
        // 挂着的时候，攻击者也改不了正在运行的这个 exe 的名字/内容（D952 的利用手法），进程退出才释放。
        private static FileStream selfImageLock;

        // 只读共享打开自身 exe 并算 SHA-256；selfImageLock 一直持有到进程结束（见上）。
        private static string HashSelfImageLocked(string path, out string err)
        {
            err = "";
            try
            {
                FileStream fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read);
                selfImageLock = fs;
                using (SHA256 sha = SHA256.Create())
                {
                    byte[] h = sha.ComputeHash(fs);
                    StringBuilder sb = new StringBuilder(64);
                    for (int i = 0; i < h.Length; i++) sb.Append(h[i].ToString("x2"));
                    return sb.ToString();
                }
            }
            catch (Exception ex)
            {
                err = ex.Message;
                return null;
            }
        }

        // 固定提权启动器脚本（以 -EncodedCommand 交给 System32 下的系统 PowerShell 以 runas 运行，不落临时脚本文件）。
        // 变量只有三处，均由父进程控制并做了转义：$src 单引号字面量（' → ''）、$want 64 位十六进制、$argB64 是 UTF-8 参数的 Base64。
        // 脚本做的事：在 %ProgramFiles%\ShuyuanUsbMaker\elev\ 下建 run-<guid> 目录（显式 DACL：仅 SYSTEM + Administrators，
        // 关闭继承）→ 把父进程给的 exe 复制进去 → 复核副本 SHA-256 == 父进程给的摘要 → 才从该目录启动副本并把参数原样转交；
        // 摘要不符/出错就删快照目录并弹白话提示，绝不启动。旧的 run-* 目录（非重解析点）在开新目录前顺手清掉。
        private static string BuildElevateScript(string srcPath, string shaHex, string argsLine)
        {
            string srcLit = (srcPath ?? "").Replace("'", "''");
            string argsB64 = Convert.ToBase64String(Encoding.UTF8.GetBytes(argsLine ?? ""));
            return
                "$ErrorActionPreference = 'Stop'\r\n" +
                "try {\r\n" +
                "  $src = '" + srcLit + "'\r\n" +
                "  $want = '" + shaHex + "'\r\n" +
                "  $argB64 = '" + argsB64 + "'\r\n" +
                "  if (-not [IO.Path]::IsPathRooted($src)) { throw '源路径不是绝对路径' }\r\n" +
                "  if ($want -notmatch '^[0-9a-f]{64}$') { throw '摘要格式不正确' }\r\n" +
                "  $root = Join-Path $env:ProgramFiles 'ShuyuanUsbMaker\\elev'\r\n" +
                "  [void][IO.Directory]::CreateDirectory($root)\r\n" +
                "  foreach ($old in [IO.Directory]::GetDirectories($root)) {\r\n" +
                "    try { if ([IO.Path]::GetFileName($old) -like 'run-*' -and ([IO.File]::GetAttributes($old) -band [IO.FileAttributes]::ReparsePoint) -eq 0) { [IO.Directory]::Delete($old, $true) } } catch { }\r\n" +
                "  }\r\n" +
                "  $dir = Join-Path $root ('run-' + [Guid]::NewGuid().ToString('N'))\r\n" +
                "  $acl = New-Object System.Security.AccessControl.DirectorySecurity\r\n" +
                "  $acl.SetAccessRuleProtection($true, $false)\r\n" +
                "  foreach ($sid in @('S-1-5-18', 'S-1-5-32-544')) {\r\n" +
                "    $r = New-Object System.Security.AccessControl.FileSystemAccessRule((New-Object System.Security.Principal.SecurityIdentifier($sid)), [System.Security.AccessControl.FileSystemRights]::FullControl, [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit', [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow)\r\n" +
                "    $acl.AddAccessRule($r)\r\n" +
                "  }\r\n" +
                "  [void][IO.Directory]::CreateDirectory($dir, $acl)\r\n" +
                "  $dst = Join-Path $dir 'shuyuan-usb-maker.exe'\r\n" +
                "  [IO.File]::Copy($src, $dst, $false)\r\n" +
                "  $sha = [Security.Cryptography.SHA256]::Create()\r\n" +
                "  $fs = [IO.File]::OpenRead($dst)\r\n" +
                "  try { $hex = ([BitConverter]::ToString($sha.ComputeHash($fs)) -replace '-', '').ToLowerInvariant() } finally { $fs.Dispose() }\r\n" +
                "  if ($hex -ne $want) { try { [IO.Directory]::Delete($dir, $true) } catch { }; throw '快照摘要与源文件不一致，已拒绝启动' }\r\n" +
                "  $argLine = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($argB64))\r\n" +
                "  $psi = New-Object System.Diagnostics.ProcessStartInfo\r\n" +
                "  $psi.FileName = $dst\r\n" +
                "  $psi.Arguments = $argLine\r\n" +
                "  $psi.WorkingDirectory = [IO.Path]::GetDirectoryName($src)\r\n" +
                "  $psi.UseShellExecute = $false\r\n" +
                "  [void][System.Diagnostics.Process]::Start($psi)\r\n" +
                "} catch {\r\n" +
                "  Add-Type -AssemblyName System.Windows.Forms\r\n" +
                "  [void][System.Windows.Forms.MessageBox]::Show(('无法以管理员身份启动：' + $_.Exception.Message), '需要管理员权限')\r\n" +
                "  exit 1\r\n" +
                "}";
        }

        // 组装提权启动信息：FileName 固定是 %SystemDirectory%\WindowsPowerShell\v1.0\powershell.exe（系统盘受保护目录、不随用户目录变），
        // 参数为 -EncodedCommand <UTF-16LE Base64 的固定脚本>，Verb=runas。--classic / --image 经脚本里的 $argB64 原样转给快照副本。
        private static ProcessStartInfo BuildElevateStartInfo(string selfPath, string shaHex, bool classic, string imageArg, out string script)
        {
            string ps = Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            string extra = classic ? "--classic" : "";
            if (!string.IsNullOrEmpty(imageArg))
                extra += (extra.Length > 0 ? " " : "") + "--image \"" + imageArg.Replace("\"", "") + "\"";
            script = BuildElevateScript(selfPath, shaHex, extra);
            string enc = Convert.ToBase64String(Encoding.Unicode.GetBytes(script));
            ProcessStartInfo psi = new ProcessStartInfo(ps);
            psi.UseShellExecute = true;
            psi.Verb = "runas";
            psi.WindowStyle = ProcessWindowStyle.Hidden;
            psi.Arguments = "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand " + enc;
            return psi;
        }

        // 测试钩子：--elevate-plan <文件> [--elevate-plan-wait <毫秒>]——走与真实自提权完全相同的构建路径（含自身只读共享锁 + 摘要），
        // 只把「将要以 runas 启动的 FileName / Arguments / 源 exe / 摘要 / 解码后的脚本」写到文件，不真的弹 UAC；wait 期间进程存活（验证 exe 锁）。
        private static int RunElevatePlan(string planPath, int waitMs, bool classic, string imageArg)
        {
            string self = Application.ExecutablePath;
            string err;
            string hex = HashSelfImageLocked(self, out err);
            if (hex == null)
            {
                try { File.WriteAllText(planPath, "ERROR=" + err + "\r\n", new UTF8Encoding(false)); } catch { }
                return 1;
            }
            string script;
            ProcessStartInfo psi = BuildElevateStartInfo(self, hex, classic, imageArg, out script);
            StringBuilder sb = new StringBuilder();
            sb.Append("FileName=" + psi.FileName + "\r\n");
            sb.Append("Arguments=" + psi.Arguments + "\r\n");
            sb.Append("UseShellExecute=" + psi.UseShellExecute + "\r\n");
            sb.Append("Verb=" + psi.Verb + "\r\n");
            sb.Append("SourceExe=" + self + "\r\n");
            sb.Append("SourceSha256=" + hex + "\r\n");
            sb.Append("ScriptBase64=" + Convert.ToBase64String(Encoding.UTF8.GetBytes(script)) + "\r\n");
            try { File.WriteAllText(planPath, sb.ToString(), new UTF8Encoding(false)); }
            catch { return 1; }
            if (waitMs > 0) Thread.Sleep(Math.Min(waitMs, 60000));
            return 0;
        }

        [STAThread]
        private static int Main(string[] args)
        {
            string imageArg = null;
            bool check = false;
            bool silent = false;
            bool showVersion = false;
            bool classic = false;       // --classic 回到原表单界面（默认是铸简台）
            bool noElevate = false;     // --no-elevate：跳过启动自提权（仅界面冒烟/截图用，写入仍被 StartWrite 的管理员检查拦下）
            string previewDir = null;
            string checkPath = null;
            string elevatePlan = null;  // --elevate-plan <文件>：测试钩子，只写启动计划不提权
            int elevatePlanWait = 0;
            for (int i = 0; i < args.Length; i++)
            {
                if (args[i] == "--image" && i + 1 < args.Length) { imageArg = args[i + 1]; i++; }
                else if (args[i] == "--check-image" && i + 1 < args.Length) { check = true; checkPath = args[i + 1]; i++; }
                else if (args[i] == "--zhuojian") { /* 兼容旧参数：默认即铸简台 */ }
                else if (args[i] == "--classic") classic = true;
                else if (args[i] == "--no-elevate") noElevate = true;
                else if (args[i] == "--zhuojian-preview" && i + 1 < args.Length) { previewDir = args[i + 1]; i++; }
                else if (args[i] == "--elevate-plan" && i + 1 < args.Length) { elevatePlan = args[i + 1]; i++; }
                else if (args[i] == "--elevate-plan-wait" && i + 1 < args.Length) { int.TryParse(args[i + 1], out elevatePlanWait); i++; }
                else if (args[i] == "--silent") silent = true;
                else if (args[i] == "--version") showVersion = true;
                else if (!args[i].StartsWith("--") && imageArg == null && File.Exists(args[i])) imageArg = args[i];
            }
            if (previewDir != null) return YingshiForm.RunPreview(previewDir);   // 离屏预览：不写盘、不提权
            if (showVersion)
            {
                string v = "shuyuan-usb-maker " + AppVersion;
                if (silent) Console.WriteLine(v);
                else MessageBox.Show(v, "版本", MessageBoxButtons.OK, MessageBoxIcon.Information);
                return 0;
            }
            if (elevatePlan != null) return RunElevatePlan(elevatePlan, elevatePlanWait, classic, imageArg);   // 测试钩子：只写启动计划，不真的提权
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
            // 图形界面启动时即请求管理员权限（UAC 一次完成，不在“开始”时关闭重启）。
            // --version / --check-image 等命令行校验不需要提权；--no-elevate 仅用于界面冒烟。
            // CR-037（D1064）：不再用 ShellExecuteEx 按「自身路径」重新打开自己（D952：exe 在用户可写目录里被改名替换，
            // 用户点「是」提升的就是替换体）。改为 runas 启动 System32 下受信任的系统 PowerShell，用 -EncodedCommand 传一段
            // 固定脚本：把自身复制进 %ProgramFiles%\ShuyuanUsbMaker\elev\run-<guid>\（仅 SYSTEM+Administrators 完全控制）
            // → 复核副本 SHA-256 == 本进程算出的自身摘要 → 才从那里启动副本。自身只读共享句柄一直持有到退出。
            if (!IsAdministrator() && !noElevate)
            {
                string self = Application.ExecutablePath;
                string hashErr;
                string selfSha = HashSelfImageLocked(self, out hashErr);
                if (selfSha == null)
                {
                    MessageBox.Show("无法确认程序自身完整性，已停止以管理员身份启动：" + hashErr, "需要管理员权限", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return 1;
                }
                string elevateScript;
                ProcessStartInfo psi = BuildElevateStartInfo(self, selfSha, classic, imageArg, out elevateScript);
                if (!File.Exists(psi.FileName))
                {
                    MessageBox.Show("找不到系统自带的 Windows PowerShell，已停止以管理员身份启动。请检查系统完整性后重试。", "需要管理员权限", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return 1;
                }
                try
                {
                    Process.Start(psi);
                    return 0;
                }
                catch (Win32Exception ex)
                {
                    if (ex.NativeErrorCode != 1223)
                        MessageBox.Show("无法以管理员身份启动: " + ex.Message, "需要管理员权限", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    return 1;
                }
            }
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            if (classic) Application.Run(new MainForm(imageArg));
            else Application.Run(new YingshiForm(imageArg));
            return 0;
        }
    }
}