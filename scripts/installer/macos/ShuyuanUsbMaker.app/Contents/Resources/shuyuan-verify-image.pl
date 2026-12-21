#!/usr/bin/perl
# Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
# SPDX-License-Identifier: Apache-2.0
#
# 枢元 OS 安装 U 盘镜像校验器（macOS 自带 Perl 版，纯核心模块，无需 Python）
# 校验规则与 Windows ShuyuanUsbMaker.cs / common/shuyuan-verify-image.py 一致。
# 用法: perl shuyuan-verify-image.pl <image>
# 退出码: 0 通过; 1 失败
use strict;
use warnings;
use Digest::SHA;
use Fcntl qw(SEEK_SET);

my @ESP_GUID = (0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
                0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B);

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

my $path = $ARGV[0];
if (!defined $path || $path eq '' || $path =~ /^-(h|help)$/) {
    print STDERR "用法: shuyuan-verify-image.pl <image>\n";
    exit 2;
}
fail("镜像文件不存在: $path") unless -f $path;

my $size = -s $path;
if ($size < 4096) {
    if (open(my $tfh, '<:raw', $path)) {
        my $head = '';
        read($tfh, $head, 4096);
        close($tfh);
        fail('镜像疑似 Git LFS 指针，不是真实 raw 镜像') if defined($head) && index($head, 'git-lfs') >= 0;
    }
    fail('镜像文件过小，不像 raw 磁盘镜像');
}
fail('镜像大小不是 512 字节扇区的整数倍') if ($size % 512) != 0;

my $sidecar = "$path.sha256";
my $expected;
my $has_sidecar = 0;
if (-f $sidecar) {
    open(my $sfh, '<:raw', $sidecar) or fail("无法读取校验文件: $sidecar");
    my $first = <$sfh>;
    close($sfh);
    $first = '' unless defined $first;
    $first =~ s/^\s+|\s+$//g;
    my ($tok) = split(/\s+/, $first);
    fail('校验文件格式无效（首字段必须是 64 位十六进制 SHA-256）: ' . $sidecar)
        unless defined($tok) && $tok =~ /^[0-9a-fA-F]{64}$/;
    $expected = lc($tok);
    $has_sidecar = 1;
}

open(my $fh, '<:raw', $path) or fail("无法打开镜像: $path ($!)");
binmode($fh);
my $sha = Digest::SHA->new(256);
my $buf = '';
while (1) {
    my $n = sysread($fh, $buf, 1024 * 1024);
    fail("读取镜像失败: $path ($!)") unless defined $n;
    last if $n == 0;
    $sha->add($buf);
}
my $actual = lc($sha->hexdigest);
if ($has_sidecar && $actual ne $expected) {
    fail("镜像 SHA-256 与 .sha256 不一致\n期望: $expected\n实际: $actual");
}

my $total_sectors = int($size / 512);
my $mbr = read_exact($fh, 0, 512);
fail('镜像缺少 MBR 55AA 签名') unless ord(substr($mbr, 510, 1)) == 0x55 && ord(substr($mbr, 511, 1)) == 0xAA;

my $hdr = read_exact($fh, 512, 512);
fail("镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）") unless substr($hdr, 0, 8) eq 'EFI PART';

my $header_size  = u32($hdr, 12);
my $header_crc   = u32($hdr, 16);
my $my_lba       = u64($hdr, 24);
my $alt_lba      = u64($hdr, 32);
my $first_usable_lba = u64($hdr, 40);
my $last_usable_lba  = u64($hdr, 48);
my $entries_lba  = u64($hdr, 72);
my $num_entries  = u32($hdr, 80);
my $entry_size   = u32($hdr, 84);
my $entries_crc  = u32($hdr, 88);

fail("GPT 头 headerSize 异常: $header_size") if $header_size < 92 || $header_size > 512;
fail("GPT 头 myLBA 应为 1，实际 $my_lba") if $my_lba != 1;
fail('镜像 GPT 头字段异常（分区项数量/大小）')
    if $num_entries < 1 || $num_entries > 4096 || $entry_size < 128 || $entry_size > 1024;
fail('镜像 GPT 分区表位置超出镜像范围') if $entries_lba <= 1 || $entries_lba >= $total_sectors;

my $hdr_zero = substr($hdr, 0, $header_size);
substr($hdr_zero, 16, 4) = "\0\0\0\0";
fail('GPT 主头 CRC32 不符（头损坏）') if crc32($hdr_zero) != $header_crc;

my $entries_bytes = $num_entries * $entry_size;
fail('镜像 GPT 分区表长度异常') if $entries_bytes <= 0 || $entries_bytes > 4 * 1024 * 1024;
fail('GPT 主分区表与可用区重叠或越界')
    if $entries_lba + int(($entries_bytes + 511) / 512) > $first_usable_lba;
fail('GPT 头可用 LBA 范围异常')
    if $first_usable_lba < 2 || $last_usable_lba < $first_usable_lba || $last_usable_lba >= $alt_lba;
my $entries = read_exact($fh, $entries_lba * 512, $entries_bytes);
fail('GPT 分区表项 CRC32 不符（分区表损坏）') if crc32($entries) != $entries_crc;

my @guid = unpack('C16', substr($entries, 0, 16));
fail('镜像 p1 不是 EFI System (EF00) 分区') unless "@guid" eq "@ESP_GUID";

if ($alt_lba != $total_sectors - 1) {
    fail("GPT 主头 alternateLBA=$alt_lba 与镜像总扇区 $total_sectors 不匹配（镜像可能被截断或有尾部附加数据）");
}
my $backup = read_exact($fh, $alt_lba * 512, 512);
fail('镜像末尾缺少 GPT 备份头（镜像可能被截断）') unless substr($backup, 0, 8) eq 'EFI PART';
my $b_header_size = u32($backup, 12);
my $b_header_crc  = u32($backup, 16);
my $b_my_lba      = u64($backup, 24);
my $b_alt_lba     = u64($backup, 32);
my $b_first_usable_lba = u64($backup, 40);
my $b_last_usable_lba  = u64($backup, 48);
my $b_entries_lba = u64($backup, 72);
my $b_num_entries = u32($backup, 80);
my $b_entry_size  = u32($backup, 84);
my $b_entries_crc = u32($backup, 88);
fail('GPT 备份头字段异常') if $b_header_size < 92 || $b_header_size > 512 || $b_my_lba != $alt_lba;
my $b_zero = substr($backup, 0, $b_header_size);
substr($b_zero, 16, 4) = "\0\0\0\0";
fail('GPT 备份头 CRC32 不符（备份头损坏）') if crc32($b_zero) != $b_header_crc;
fail("GPT 备份头 alternateLBA 应为 1，实际 $b_alt_lba") if $b_alt_lba != 1;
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

close($fh);
print "[OK] 镜像校验通过\n";
print "SIZE=$size\n";
print "TOTAL_SECTORS=$total_sectors\n";
print "SHA256=$actual\n";
print "SIDECAR=$has_sidecar\n";
print "GPT=主/备份头与 CRC32 正常; p1 = EFI System (EF00)\n";
exit 0;