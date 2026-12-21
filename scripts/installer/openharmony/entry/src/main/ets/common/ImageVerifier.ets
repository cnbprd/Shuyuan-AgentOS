/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * 镜像校验（OpenHarmony / ArkTS）：与 Windows ShuyuanUsbMaker.cs、Linux/macOS 校验器同规格。
 * 校验项：大小 >=4096 且 512 字节整数倍；MBR 55AA；GPT 'EFI PART' 主头 CRC32；
 * 主分区表项 CRC32 与布局范围；p1 = EFI System GUID；alternateLBA = 总扇区-1；
 * 备份 GPT 头（MyLBA/AlternateLBA=1/CRC32）与备份分区表项数组（位置/CRC32/与主表一致）；
 * 全文件 SHA-256（分块读取，进度回调）。
 */
import { fileIo as fs } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

const ESP_GUID: number[] = [
  0x28, 0x73, 0x2A, 0xC1, 0x1F, 0xF8, 0xD2, 0x11,
  0xBA, 0x4B, 0x00, 0xA0, 0xC9, 0x3E, 0xC9, 0x3B
];

export interface ImageInfo {
  uri: string;
  size: number;
  totalSectors: number;
  sha256: string;
  p1GuidText: string;
}

export type ProgressCallback = (percent: number, stage: string) => void;

function copyBytes(src: Uint8Array, start: number, length: number): Uint8Array {
  const out = new Uint8Array(length);
  for (let i = 0; i < length; i++) {
    out[i] = src[start + i];
  }
  return out;
}

function bytesEqual(a: Uint8Array, b: Uint8Array, length: number): boolean {
  if (a.length < length || b.length < length) {
    return false;
  }
  for (let i = 0; i < length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

function readU32LE(view: DataView, offset: number): number {
  return view.getUint32(offset, true) >>> 0;
}

function readU64LE(view: DataView, offset: number): number {
  const lo = view.getUint32(offset, true) >>> 0;
  const hi = view.getUint32(offset + 4, true) >>> 0;
  if (hi > 0x1FFFFF) {
    throw new Error('GPT 字段数值超出支持范围（>2^53）');
  }
  return hi * 4294967296 + lo;
}

function readU32BE(view: DataView, offset: number): number {
  return view.getUint32(offset, false) >>> 0;
}

export function crc32(data: Uint8Array): number {
  const table: number[] = [];
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      if ((c & 1) !== 0) {
        c = (0xEDB88320 ^ (c >>> 1)) >>> 0;
      } else {
        c = c >>> 1;
      }
    }
    table.push(c >>> 0);
  }
  let crc = 0xFFFFFFFF;
  for (let i = 0; i < data.length; i++) {
    const idx = ((crc ^ data[i]) & 0xFF) >>> 0;
    crc = ((crc >>> 8) ^ table[idx]) >>> 0;
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}

function bytesToHex(data: Uint8Array): string {
  const hexChars = '0123456789abcdef';
  let out = '';
  for (let i = 0; i < data.length; i++) {
    const b = data[i] & 0xFF;
    out += hexChars.charAt((b >>> 4) & 0x0F);
    out += hexChars.charAt(b & 0x0F);
  }
  return out;
}

function readExact(fd: number, offset: number, length: number): Uint8Array {
  const out = new Uint8Array(length);
  let got = 0;
  // fileIo.readSync 返回实际读到的字节数，允许短读（短读不等于 EOF）。
  // 旧实现只调用一次并要求 n === length，遇到短读会把合法镜像判成损坏。
  while (got < length) {
    const remain = length - got;
    const ab = new ArrayBuffer(remain);
    const n = fs.readSync(fd, ab, { offset: offset + got, length: remain });
    if (n <= 0) {
      throw new Error(`读取镜像失败：偏移 ${offset + got} 期望 ${remain} 字节，实际 ${n} 字节（提前 EOF）`);
    }
    if (n > remain) {
      throw new Error(`读取镜像失败：偏移 ${offset + got} 返回字节数 ${n} 超过请求 ${remain}`);
    }
    out.set(new Uint8Array(ab, 0, n), got);
    got += n;
  }
  return out;
}

function validateGptStructure(fd: number, size: number): number {
  const totalSectors = Math.floor(size / 512);

  const mbr = readExact(fd, 0, 512);
  if (mbr[510] !== 0x55 || mbr[511] !== 0xAA) {
    throw new Error('镜像缺少 MBR 55AA 签名');
  }

  const hdr = readExact(fd, 512, 512);
  const sig = String.fromCharCode(hdr[0], hdr[1], hdr[2], hdr[3], hdr[4], hdr[5], hdr[6], hdr[7]);
  if (sig !== 'EFI PART') {
    throw new Error("镜像缺少 GPT 'EFI PART' 签名（需要 GPT + UEFI 布局）");
  }
  const hv = new DataView(hdr.buffer);
  const headerSize = readU32LE(hv, 12);
  const headerCrc = readU32LE(hv, 16);
  const myLba = readU64LE(hv, 24);
  const altLba = readU64LE(hv, 32);
  const firstUsableLba = readU64LE(hv, 40);
  const lastUsableLba = readU64LE(hv, 48);
  const entriesLba = readU64LE(hv, 72);
  const numEntries = readU32LE(hv, 80);
  const entrySize = readU32LE(hv, 84);
  const entriesCrc = readU32LE(hv, 88);

  if (headerSize < 92 || headerSize > 512) {
    throw new Error(`GPT 头 headerSize 异常: ${headerSize}`);
  }
  if (myLba !== 1) {
    throw new Error(`GPT 头 myLBA 应为 1，实际 ${myLba}`);
  }
  if (numEntries < 1 || numEntries > 4096 || entrySize < 128 || entrySize > 1024) {
    throw new Error('镜像 GPT 头字段异常（分区项数量/大小）');
  }
  if (entriesLba <= 1 || entriesLba >= totalSectors) {
    throw new Error('镜像 GPT 分区表位置超出镜像范围');
  }
  const hdrCopy = copyBytes(hdr, 0, headerSize);
  hdrCopy[16] = 0;
  hdrCopy[17] = 0;
  hdrCopy[18] = 0;
  hdrCopy[19] = 0;
  if (crc32(hdrCopy) !== headerCrc) {
    throw new Error('GPT 主头 CRC32 不符（头损坏）');
  }

  const entriesBytes = numEntries * entrySize;
  if (entriesBytes <= 0 || entriesBytes > 4 * 1024 * 1024) {
    throw new Error('镜像 GPT 分区表长度异常');
  }
  const entriesSectors = Math.floor((entriesBytes + 511) / 512);
  if (entriesSectors > firstUsableLba || entriesLba > firstUsableLba - entriesSectors) {
    throw new Error('GPT 主分区表与可用区重叠或越界');
  }
  if (firstUsableLba < 2 || lastUsableLba < firstUsableLba || lastUsableLba >= altLba) {
    throw new Error('GPT 头可用 LBA 范围异常');
  }
  const entries = readExact(fd, entriesLba * 512, entriesBytes);
  if (crc32(entries) !== entriesCrc) {
    throw new Error('GPT 分区表项 CRC32 不符（分区表损坏）');
  }
  const esp = new Uint8Array(ESP_GUID);
  if (!bytesEqual(entries, esp, 16)) {
    throw new Error('镜像 p1 不是 EFI System (EF00) 分区');
  }

  if (altLba !== totalSectors - 1) {
    throw new Error(`GPT 主头 alternateLBA=${altLba} 与镜像总扇区 ${totalSectors} 不匹配（镜像可能被截断或有尾部附加数据）`);
  }
  const backup = readExact(fd, altLba * 512, 512);
  const bsig = String.fromCharCode(backup[0], backup[1], backup[2], backup[3], backup[4], backup[5], backup[6], backup[7]);
  if (bsig !== 'EFI PART') {
    throw new Error('镜像末尾缺少 GPT 备份头（镜像可能被截断）');
  }
  const bv = new DataView(backup.buffer);
  const bHeaderSize = readU32LE(bv, 12);
  const bHeaderCrc = readU32LE(bv, 16);
  const bMyLba = readU64LE(bv, 24);
  const bAltLba = readU64LE(bv, 32);
  const bFirstUsableLba = readU64LE(bv, 40);
  const bLastUsableLba = readU64LE(bv, 48);
  const bEntriesLba = readU64LE(bv, 72);
  const bNumEntries = readU32LE(bv, 80);
  const bEntrySize = readU32LE(bv, 84);
  const bEntriesCrc = readU32LE(bv, 88);
  if (bHeaderSize < 92 || bHeaderSize > 512 || bMyLba !== altLba) {
    throw new Error('GPT 备份头字段异常');
  }
  const bCopy = copyBytes(backup, 0, bHeaderSize);
  bCopy[16] = 0;
  bCopy[17] = 0;
  bCopy[18] = 0;
  bCopy[19] = 0;
  if (crc32(bCopy) !== bHeaderCrc) {
    throw new Error('GPT 备份头 CRC32 不符（备份头损坏）');
  }
  if (bAltLba !== 1) {
    throw new Error(`GPT 备份头 alternateLBA 应为 1，实际 ${bAltLba}`);
  }
  if (bFirstUsableLba !== firstUsableLba || bLastUsableLba !== lastUsableLba) {
    throw new Error('GPT 备份头可用 LBA 范围与主头不一致');
  }
  if (bNumEntries !== numEntries || bEntrySize !== entrySize) {
    throw new Error('GPT 备份头分区项数量/大小与主头不一致');
  }
  if (bEntriesCrc !== entriesCrc) {
    throw new Error('GPT 备份分区表项 CRC32 与主头不一致');
  }
  const backupEntriesBytes = bNumEntries * bEntrySize;
  if (backupEntriesBytes <= 0 || backupEntriesBytes > 4 * 1024 * 1024) {
    throw new Error('GPT 备份分区表长度异常');
  }
  if (bEntriesLba <= bLastUsableLba || bEntriesLba >= altLba) {
    throw new Error('GPT 备份分区表位置超出镜像范围');
  }
  const backupEntriesSectors = Math.floor((backupEntriesBytes + 511) / 512);
  if (bEntriesLba + backupEntriesSectors > altLba) {
    throw new Error('GPT 备份分区表与备份头重叠或越界');
  }
  const backupEntries = readExact(fd, bEntriesLba * 512, backupEntriesBytes);
  if (crc32(backupEntries) !== bEntriesCrc) {
    throw new Error('GPT 备份分区表项 CRC32 不符（备份分区表损坏）');
  }
  if (!bytesEqual(backupEntries, entries, backupEntriesBytes)) {
    throw new Error('GPT 备份分区表项与主分区表不一致');
  }
  return totalSectors;
}

async function computeSha256(fd: number, size: number, progress: ProgressCallback): Promise<string> {
  const CHUNK = 256 * 1024;
  const ab = new ArrayBuffer(CHUNK);
  const md = cryptoFramework.createMd('SHA256');
  let pos = 0;
  let lastPercent = -1;
  while (pos < size) {
    const want = Math.min(CHUNK, size - pos);
    const n = fs.readSync(fd, ab, { offset: pos, length: want });
    if (n <= 0) {
      throw new Error(`计算 SHA-256 时读取镜像失败（偏移 ${pos}）`);
    }
    const view = new Uint8Array(ab, 0, n);
    const blob: cryptoFramework.DataBlob = { data: view };
    md.updateSync(blob);
    pos += n;
    const percent = Math.floor(pos * 100 / size);
    if (percent !== lastPercent) {
      lastPercent = percent;
      progress(percent, '正在计算镜像 SHA-256');
      await nextTick();
    }
  }
  const digest = md.digestSync();
  return bytesToHex(digest.data);
}

function nextTick(): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, 0);
  });
}

export function isValidSha256Hex(text: string): boolean {
  const s = text.trim().toLowerCase();
  if (s.length !== 64) {
    return false;
  }
  for (let i = 0; i < 64; i++) {
    const c = s.charAt(i);
    const isDigit = c >= '0' && c <= '9';
    const isHex = c >= 'a' && c <= 'f';
    if (!isDigit && !isHex) {
      return false;
    }
  }
  return true;
}

/**
 * 校验安装镜像。expectedSha 为空表示不做旁路比对（仍计算并返回 SHA-256）。
 */
export async function verifyImage(uri: string, expectedSha: string, progress: ProgressCallback): Promise<ImageInfo> {
  let expected = expectedSha.trim().toLowerCase();
  if (expected.length > 0 && !isValidSha256Hex(expected)) {
    throw new Error('期望 SHA-256 格式无效：必须是 64 位十六进制');
  }
  progress(0, '正在打开镜像');
  const file = fs.openSync(uri, fs.OpenMode.READ_ONLY);
  const fd = file.fd;
  try {
    const stat = fs.statSync(fd);
    const size = stat.size;
    if (size < 4096) {
      throw new Error('镜像文件过小，不像 raw 磁盘镜像');
    }
    if (size % 512 !== 0) {
      throw new Error('镜像大小不是 512 字节扇区的整数倍');
    }
    progress(0, '正在校验 GPT / CRC32');
    const totalSectors = validateGptStructure(fd, size);
    await Promise.resolve();
    const sha = await computeSha256(fd, size, progress);
    if (expected.length > 0 && sha !== expected) {
      throw new Error(`镜像 SHA-256 与期望不一致\n期望: ${expected}\n实际: ${sha}`);
    }
    const info: ImageInfo = {
      uri: uri,
      size: size,
      totalSectors: totalSectors,
      sha256: sha,
      p1GuidText: 'C12A7328-F81F-11D2-BA4B-00A0C93EC93B'
    };
    return info;
  } finally {
    fs.closeSync(fd);
  }
}

export function readU32BigEndian(data: Uint8Array, offset: number): number {
  const dv = new DataView(data.buffer, data.byteOffset, data.byteLength);
  return readU32BE(dv, offset);
}