#!/usr/bin/perl
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 枢元 OS 安装 U 盘镜像校验器（macOS 自带 Perl 版，纯核心模块，无需 Python）
# 核心校验项与 Windows ShuyuanUsbMaker.cs / common/shuyuan-verify-image.py 对齐，
# 并额外校验文件类型/符号链接、sidecar、MBR 0xEE、GPT 保留字段与分区几何。
# 镜像与 sidecar 必须是非符号链接的普通文件；以 O_NOFOLLOW|O_NONBLOCK 单次打开，
# 同一 fd 读 hash 与 GPT，并复核 fstat 身份（dev/ino/size/mtime/ctime）与路径 inode。
# 用法: perl shuyuan-verify-image.pl <image>
# 退出码: 0 通过; 1 失败; 2 参数错误。
use strict;
use warnings;
use Digest::SHA;
use Errno qw(ENOENT);
use Fcntl qw(SEEK_SET O_RDONLY O_NONBLOCK);

my @ESP_GUID = (0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
                0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B);
my $ZERO_GUID = "\0" x 16;
my $MAX_SIDECAR_LINE = 4096;
my $USAGE = "用法: shuyuan-verify-image.pl <image>\n";
my $NOFOLLOW = eval { Fcntl::O_NOFOLLOW() };
$NOFOLLOW = 0 unless defined $NOFOLLOW;

my @CRC_TABLE;
sub crc32 {
    my ($data) = @_;
    if (!@CRC_TABLE) {
        for my $n (0 .. 255) {
            my $c = $n;
            for (1 .. 8) {
                $c = ($c & 1) ? (0xEDB88320 ^ ($c >> 1)) : ($c >> 1);
            }
            $CRC_TABLE[$n] = $c & 0xFFFFFFFF;
        }
    }
    my $crc = 0xFFFFFFFF;
    for my $b (unpack('C*', $data)) {
        $crc = $CRC_TABLE[($crc ^ $b) & 0xFF] ^ ($crc >> 8);
    }
    return $crc ^ 0xFFFFFFFF;
}

sub fail {
    my ($msg) = @_;
    print STDERR "[FAIL] $msg\n";
    exit 1;
}

sub is_symlink_mode { return (($_[0] & 0170000) == 0120000); }
sub is_regular_mode { return (($_[0] & 0170000) == 0100000); }

sub check_same_identity {
    my ($fh, $before, $label) = @_;
    my @now = stat($fh);
    fail("$label读取期间无法 fstat") unless @now;
    for my $i (0, 1, 7, 9, 10) {
        fail("$label在读取期间发生变化") if $now[$i] != $before->[$i];
    }
}

sub check_path_identity {
    my ($path, $before, $label) = @_;
    my @cur = lstat($path);
    fail("$label路径在校验期间被移除: $path") unless @cur;
    fail("$label路径在校验期间被替换: $path")
        unless $cur[0] == $before->[0] && $cur[1] == $before->[1];
}

sub open_regular {
    my ($path, $label, $missing) = @_;
    my @lst = lstat($path);
    fail($missing) unless @lst;
    fail("$label不能是符号链接: $path") if is_symlink_mode($lst[2]);
    fail("$label不是普通文件: $path") unless is_regular_mode($lst[2]);
    my $flags = O_RDONLY | O_NONBLOCK | $NOFOLLOW;
    sysopen(my $fh, $path, $flags) or fail("无法打开$label: $path ($!)");
    my @st = stat($fh);
    unless (@st) {
        close($fh);
        fail("无法读取$label状态: $path ($!)");
    }
    unless (is_regular_mode($st[2])) {
        close($fh);
        fail("$label不是普通文件: $path");
    }
    return ($fh, \@st);
}

sub read_sidecar {
    my ($path) = @_;
    my $sidecar = "$path.sha256";
    my @lst = lstat($sidecar);
    unless (@lst) {
        return (0, undef) if $! == ENOENT;
        fail("无法读取校验文件: $sidecar ($!)");
    }
    fail("校验文件不能是符号链接: $sidecar") if is_symlink_mode($lst[2]);
    fail("校验文件不是普通文件: $sidecar") unless is_regular_mode($lst[2]);
    my ($sfh, $sst) = open_regular($sidecar, '校验文件', "校验文件不存在: $sidecar");
    my $buf = '';
    my $n = sysread($sfh, $buf, $MAX_SIDECAR_LINE + 1);
    unless (defined $n) {
        close($sfh);
        fail("无法读取校验文件: $sidecar ($!)");
    }
    check_same_identity($sfh, $sst, '校验文件');
    check_path_identity($sidecar, $sst, '校验文件');
    close($sfh);
    my $nl = index($buf, "\n");
    my $line = $nl >= 0 ? substr($buf, 0, $nl) : $buf;
    fail("校验文件首行过长（上限 $MAX_SIDECAR_LINE 字节）: $sidecar")
        if length($line) > $MAX_SIDECAR_LINE;
    $line =~ s/^\s+|\s+$//g;
    my ($tok) = split(/\s+/, $line);
    fail('校验文件格式无效（首字段必须是 64 位十六进制 SHA-256）: ' . $sidecar)
        unless defined $tok && $tok =~ /^[0-9a-fA-F]{64}$/;
    return (1, lc($tok));
}

sub read_exact {
    my ($fh, $off, $len) = @_;
    sysseek($fh, $off, SEEK_SET) or fail("seek 失败: $!");
    my $buf = '';
    while (length($buf) < $len) {
        my $chunk = '';
        my $got = sysread($fh, $chunk, $len - length($buf));
        fail('读取镜像时提前结束') if !defined($got) || $got == 0;
        $buf .= $chunk;
    }
    return $buf;
}

sub u32 { return unpack('V', substr($_[0], $_[1], 4)); }
sub u64 { return unpack('Q<', substr($_[0], $_[1], 8)); }

sub validate_partitions {
    my ($entries, $num_entries, $entry_size, $first_usable, $last_usable) = @_;
    fail('镜像 p1 不是 EFI System (EF00) 分区')
        unless substr($entries, 0, 16) eq pack('C16', @ESP_GUID);
    my %seen;
    my @ranges;
    for my $i (0 .. $num_entries - 1) {
        my $e = substr($entries, $i * $entry_size, $entry_size);
        next if substr($e, 0, 16) eq $ZERO_GUID;
        my $unique = substr($e, 16, 16);
        fail('GPT 分区项 ' . ($i + 1) . ' 唯一 GUID 为空') if $unique eq $ZERO_GUID;
        fail('GPT 分区项 ' . ($i + 1) . ' 唯一 GUID 重复') if $seen{$unique}++;
        my $first_lba = u64($e, 32);
        my $last_lba = u64($e, 40);
        fail("GPT 分区项 " . ($i + 1) . " LBA 范围倒置: $first_lba > $last_lba")
            if $first_lba > $last_lba;
        fail("GPT 分区项 " . ($i + 1) . " LBA 超出可用区: $first_lba..$last_lba (可用 $first_usable..$last_usable)")
            if $first_lba < $first_usable || $last_lba > $last_usable;
        push @ranges, [$first_lba, $last_lba, $i + 1];
    }
    fail('GPT 没有有效分区项') unless @ranges;
    @ranges = sort { $a->[0] <=> $b->[0] || $a->[1] <=> $b->[1] } @ranges;
    my $prev_last;
    for my $r (@ranges) {
        fail('GPT 分区项 ' . $r->[2] . ' 与前一分区重叠')
            if defined($prev_last) && $r->[0] <= $prev_last;
        $prev_last = $r->[1];
    }
}

my $path;
if (@ARGV == 1 && $ARGV[0] =~ /^-(h|help)$/) {
    print STDERR $USAGE;
    exit 2;
}
if (@ARGV == 2 && $ARGV[0] eq '--') {
    $path = $ARGV[1];
} elsif (@ARGV == 1 && $ARGV[0] ne '' && $ARGV[0] !~ /^-/) {
    $path = $ARGV[0];
} else {
    print STDERR $USAGE;
    exit 2;
}
fail("镜像路径为空") if !defined($path) || $path eq '';

my ($fh, $st) = open_regular($path, '镜像文件', "镜像文件不存在: $path");
my $size = $st->[7];
if ($size < 4096) {
    sysseek($fh, 0, SEEK_SET) or fail("seek 失败: $!");
    my $head = '';
    sysread($fh, $head, 4096);
    fail('镜像疑似 Git LFS 指针，不是真实 raw 镜像') if index($head, 'git-lfs') >= 0;
    fail('镜像文件过小，不像 raw 磁盘镜像');
}
fail('镜像大小不是 512 字节扇区的整数倍') if ($size % 512) != 0;

my ($has_sidecar, $expected) = read_sidecar($path);
sysseek($fh, 0, SEEK_SET) or fail("seek 失败: $!");
my $sha = Digest::SHA->new(256);
my $buf = '';
while (1) {
    my $n = sysread($fh, $buf, 1024 * 1024);
    fail("读取镜像失败: $path ($!)") unless defined $n;
    last if $n == 0;
    $sha->add($buf);
}
check_same_identity($fh, $st, '镜像文件');
my $actual = lc($sha->hexdigest);
if ($has_sidecar && $actual ne $expected) {
    fail("镜像 SHA-256 与 .sha256 不一致\n期望: $expected\n实际: $actual");
}

my $total_sectors = int($size / 512);
my $mbr = read_exact($fh, 0, 512);
fail('镜像缺少 MBR 55AA 签名') unless ord(substr($mbr, 510, 1)) == 0x55 && ord(substr($mbr, 511, 1)) == 0xAA;
my $has_ee = 0;
for my $i (0 .. 3) {
    $has_ee = 1 if ord(substr($mbr, 446 + 16 * $i + 4, 1)) == 0xEE;
}
fail('镜像 MBR 缺少 0xEE 保护分区表项') unless $has_ee;

my $hdr = read_exact($fh, 512, 512);
fail("镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）") unless substr($hdr, 0, 8) eq 'EFI PART';

my $revision     = u32($hdr, 8);
my $header_size  = u32($hdr, 12);
my $header_crc   = u32($hdr, 16);
my $my_lba       = u64($hdr, 24);
my $alt_lba      = u64($hdr, 32);
my $first_usable_lba = u64($hdr, 40);
my $last_usable_lba  = u64($hdr, 48);
my $disk_guid    = substr($hdr, 56, 16);
my $entries_lba  = u64($hdr, 72);
my $num_entries  = u32($hdr, 80);
my $entry_size   = u32($hdr, 84);
my $entries_crc  = u32($hdr, 88);

fail(sprintf('GPT 头 revision 异常: 0x%08x', $revision)) if $revision != 0x00010000;
fail("GPT 头 headerSize 异常: $header_size") if $header_size < 92 || $header_size > 512;
fail('GPT 头保留字段非零') if substr($hdr, 20, 4) ne "\0\0\0\0";
fail("GPT 头 myLBA 应为 1，实际 $my_lba") if $my_lba != 1;
fail('镜像 GPT 头字段异常（分区项数量/大小）')
    if $num_entries < 1 || $num_entries > 4096 || $entry_size < 128 || $entry_size > 1024;
fail('镜像 GPT 分区表位置超出镜像范围') if $entries_lba <= 1 || $entries_lba >= $total_sectors;

my $hdr_zero = substr($hdr, 0, $header_size);
substr($hdr_zero, 16, 4) = "\0\0\0\0";
fail('GPT 主头 CRC32 不符（头损坏）') if crc32($hdr_zero) != $header_crc;

my $entries_bytes = $num_entries * $entry_size;
fail('镜像 GPT 分区表长度异常') if $entries_bytes <= 0 || $entries_bytes > 4 * 1024 * 1024;
my $entries_sectors = int(($entries_bytes + 511) / 512);
fail('GPT 主分区表与可用区重叠或越界')
    if $entries_lba + $entries_sectors > $first_usable_lba;
fail('GPT 头可用 LBA 范围异常')
    if $first_usable_lba < 2 || $last_usable_lba < $first_usable_lba || $last_usable_lba >= $alt_lba;
my $entries = read_exact($fh, $entries_lba * 512, $entries_bytes);
fail('GPT 分区表项 CRC32 不符（分区表损坏）') if crc32($entries) != $entries_crc;
validate_partitions($entries, $num_entries, $entry_size, $first_usable_lba, $last_usable_lba);

if ($alt_lba != $total_sectors - 1) {
    fail("GPT 主头 alternateLBA=$alt_lba 与镜像总扇区 $total_sectors 不匹配（镜像可能被截断或有尾部附加数据）");
}
my $backup = read_exact($fh, $alt_lba * 512, 512);
fail('镜像末尾缺少 GPT 备份头（镜像可能被截断）') unless substr($backup, 0, 8) eq 'EFI PART';
my $b_revision   = u32($backup, 8);
my $b_header_size = u32($backup, 12);
my $b_header_crc = u32($backup, 16);
my $b_my_lba     = u64($backup, 24);
my $b_alt_lba    = u64($backup, 32);
my $b_first_usable_lba = u64($backup, 40);
my $b_last_usable_lba  = u64($backup, 48);
my $b_disk_guid  = substr($backup, 56, 16);
my $b_entries_lba = u64($backup, 72);
my $b_num_entries = u32($backup, 80);
my $b_entry_size = u32($backup, 84);
my $b_entries_crc = u32($backup, 88);
fail(sprintf('GPT 备份头 revision 异常: 0x%08x', $b_revision)) if $b_revision != 0x00010000;
fail('GPT 备份头字段异常') if $b_header_size < 92 || $b_header_size > 512 || $b_my_lba != $alt_lba;
fail('GPT 备份头保留字段非零') if substr($backup, 20, 4) ne "\0\0\0\0";
my $b_zero = substr($backup, 0, $b_header_size);
substr($b_zero, 16, 4) = "\0\0\0\0";
fail('GPT 备份头 CRC32 不符（备份头损坏）') if crc32($b_zero) != $b_header_crc;
fail("GPT 备份头 alternateLBA 应为 1，实际 $b_alt_lba") if $b_alt_lba != 1;
fail('GPT 备份头磁盘 GUID 与主头不一致') if $b_disk_guid ne $disk_guid;
fail('GPT 备份头可用 LBA 范围与主头不一致')
    if $b_first_usable_lba != $first_usable_lba || $b_last_usable_lba != $last_usable_lba;
fail('GPT 备份头分区项数量/大小与主头不一致')
    if $b_num_entries != $num_entries || $b_entry_size != $entry_size;
fail('GPT 备份分区表项 CRC32 与主头不一致') if $b_entries_crc != $entries_crc;
my $backup_entries_bytes = $b_num_entries * $b_entry_size;
fail('GPT 备份分区表长度异常') if $backup_entries_bytes <= 0 || $backup_entries_bytes > 4 * 1024 * 1024;
my $backup_entries_sectors = int(($backup_entries_bytes + 511) / 512);
fail('GPT 备份分区表位置超出镜像范围')
    if $b_entries_lba <= $b_last_usable_lba || $b_entries_lba >= $alt_lba;
fail('GPT 备份分区表与备份头重叠或越界')
    if $b_entries_lba + $backup_entries_sectors > $alt_lba;
my $backup_entries = read_exact($fh, $b_entries_lba * 512, $backup_entries_bytes);
fail('GPT 备份分区表项 CRC32 不符（备份分区表损坏）')
    if crc32($backup_entries) != $b_entries_crc;
fail('GPT 备份分区表项与主分区表不一致') if $backup_entries ne $entries;

check_same_identity($fh, $st, '镜像文件');
check_path_identity($path, $st, '镜像文件');
close($fh);
print "[OK] 镜像校验通过\n";
print "SIZE=$size\n";
print "TOTAL_SECTORS=$total_sectors\n";
print "SHA256=$actual\n";
print "SIDECAR=$has_sidecar\n";
print "GPT=主/备份头与 CRC32 正常; p1 = EFI System (EF00)\n";
exit 0;