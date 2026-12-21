/*
 * Copyright (c) 2026 枢元智能体操作系统 (Shuyuan AgentOS)
 * SPDX-License-Identifier: Apache-2.0
 *
 * OpenHarmony USB 大容量存储写入器（USB Mass Storage Bulk-Only Transport + SCSI）。
 * 普通 HAP 无法申请 system_basic 级 ScsiPeripheralDDK 权限，因此用 usbManager.bulkTransfer
 * 自行实现 CBW/CSW：INQUIRY / TEST UNIT READY / READ CAPACITY(10) / WRITE(10) / READ(10) /
 * SYNCHRONIZE CACHE(10)。仅支持 USB BOT（interface class 0x08 / subclass 0x06 / protocol 0x50），
 * 不支持 UASP-only 设备。
 */
import { usbManager } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';

const EP_TYPE_BULK: number = 2;
const DIR_OUT: number = 0x00;
const DIR_IN: number = 0x80;
const BOT_PROTOCOL: number = 0x50;
const MASS_STORAGE_CLASS: number = 0x08;
const SCSI_TRANSFER_MAX_BYTES: number = 128 * 1024; // 128 KiB < 200 KB usbManager 单次限制

export interface UsbDiskInfo {
  key: string;
  title: string;
  detail: string;
  device: Readonly<usbManager.USBDevice>;
}

export interface WriteOptions {
  imageUri: string;
  imageSize: number;
  expectedSha: string;
  verify: boolean;
  onProgress: (percent: number, stage: string) => void;
  onLog: (line: string) => void;
}

export interface ProbeInfo {
  vendor: string;
  product: string;
  capacityBytes: number;
  blockSize: number;
}

export type LogCallback = (line: string) => void;

function hex4(v: number): string {
  const s = (v & 0xFFFF).toString(16).toUpperCase();
  if (s.length === 1) {
    return '000' + s;
  }
  if (s.length === 2) {
    return '00' + s;
  }
  if (s.length === 3) {
    return '0' + s;
  }
  return s;
}

function asciiTrim(bytes: Uint8Array, start: number, len: number): string {
  let out = '';
  const end = Math.min(bytes.length, start + len);
  for (let i = start; i < end; i++) {
    const c = bytes[i] & 0xFF;
    if (c >= 0x20 && c <= 0x7E) {
      out += String.fromCharCode(c);
    }
  }
  return out.trim();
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

function isValidSha256Hex(s: string): boolean {
  if (s.length !== 64) {
    return false;
  }
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    const isDigit = c >= 0x30 && c <= 0x39;
    const isLower = c >= 0x61 && c <= 0x66;
    const isUpper = c >= 0x41 && c <= 0x46;
    if (!isDigit && !isLower && !isUpper) {
      return false;
    }
  }
  return true;
}

function delay(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(() => {
      resolve();
    }, ms);
  });
}

export function findBotInterface(device: Readonly<usbManager.USBDevice>): usbManager.USBInterface | undefined {
  const configs = device.configs;
  for (let i = 0; i < configs.length; i++) {
    const ifaces = configs[i].interfaces;
    for (let j = 0; j < ifaces.length; j++) {
      const iface = ifaces[j];
      if (iface.clazz === MASS_STORAGE_CLASS && iface.subClass === 6 && iface.protocol === BOT_PROTOCOL) {
        return iface;
      }
    }
  }
  return undefined;
}

export function scanUsbDisks(): UsbDiskInfo[] {
  const result: UsbDiskInfo[] = [];
  try {
    const devices = usbManager.getDevices();
    for (let i = 0; i < devices.length; i++) {
      const dev = devices[i];
      const iface = findBotInterface(dev);
      if (iface === undefined) {
        continue;
      }
      const product = dev.productName.length > 0 ? dev.productName : (dev.manufacturerName.length > 0 ? dev.manufacturerName : 'USB 存储设备');
      const info: UsbDiskInfo = {
        key: dev.name,
        title: product,
        detail: `VID ${hex4(dev.vendorId)} · PID ${hex4(dev.productId)} · 总线 ${dev.busNum} · 地址 ${dev.devAddress}`,
        device: dev
      };
      result.push(info);
    }
  } catch (e) {
    return result;
  }
  return result;
}

export class UsbBotWriter {
  private pipe: usbManager.USBDevicePipe | null = null;
  private iface: usbManager.USBInterface | null = null;
  private epOut: usbManager.USBEndpoint | null = null;
  private epIn: usbManager.USBEndpoint | null = null;
  private tag: number = 1;
  private isOpen: boolean = false;
  private capacityBytes: number = 0;

  async open(device: Readonly<usbManager.USBDevice>, log: LogCallback): Promise<ProbeInfo> {
    const iface = findBotInterface(device);
    if (iface === undefined) {
      throw new Error('该 USB 设备不是 USB Mass Storage Bulk-Only (BOT) 设备');
    }
    let outEp: usbManager.USBEndpoint | null = null;
    let inEp: usbManager.USBEndpoint | null = null;
    for (let i = 0; i < iface.endpoints.length; i++) {
      const ep = iface.endpoints[i];
      if (ep.type !== EP_TYPE_BULK) {
        continue;
      }
      if (ep.direction === DIR_OUT) {
        outEp = ep;
      } else if (ep.direction === DIR_IN) {
        inEp = ep;
      }
    }
    if (outEp === null || inEp === null) {
      throw new Error('未找到 Bulk-OUT / Bulk-IN 端点，无法使用 BOT 协议写入');
    }

    log(`请求 USB 访问权限: ${device.name}`);
    let granted = false;
    try {
      granted = await usbManager.requestRight(device.name);
    } catch (e) {
      throw new Error('请求 USB 访问权限失败: ' + (e as Error).message);
    }
    if (!granted) {
      throw new Error('未获得 USB 设备访问权限（用户拒绝了授权）');
    }

    try {
      this.pipe = usbManager.connectDevice(device as usbManager.USBDevice) as usbManager.USBDevicePipe;
    } catch (e) {
      throw new Error('连接 USB 设备失败: ' + (e as Error).message);
    }
    this.iface = iface;
    this.epOut = outEp;
    this.epIn = inEp;

    let ret = -1;
    try {
      ret = usbManager.claimInterface(this.pipe, iface, true);
    } catch (e) {
      await this.close();
      throw new Error('claimInterface 异常: ' + (e as Error).message);
    }
    if (ret !== 0) {
      await this.close();
      throw new Error(`claimInterface 失败（返回 ${ret}）`);
    }
    ret = usbManager.setInterface(this.pipe, iface);
    if (ret !== 0) {
      await this.close();
      throw new Error(`setInterface 失败（返回 ${ret}）`);
    }
    this.isOpen = true;
    log(`已接管接口 ${iface.id}：Bulk-OUT 0x${hex4(outEp.address)} / Bulk-IN 0x${hex4(inEp.address)}`);

    try {
      await this.waitUnitReady(log);
      const probe = await this.probe(log);
      this.capacityBytes = probe.capacityBytes;
      return probe;
    } catch (e) {
      await this.close();
      throw new Error((e as Error).message);
    }
  }

  async close(): Promise<void> {
    if (this.pipe !== null) {
      try {
        if (this.iface !== null) {
          usbManager.releaseInterface(this.pipe, this.iface);
        }
      } catch (e) {
        // 忽略释放接口异常
      }
      try {
        usbManager.closePipe(this.pipe);
      } catch (e) {
        // 忽略关闭管道异常
      }
    }
    this.pipe = null;
    this.iface = null;
    this.epOut = null;
    this.epIn = null;
    this.isOpen = false;
    this.capacityBytes = 0;
  }

  private async bulkOut(data: Uint8Array, timeoutMs: number): Promise<void> {
    const pipe = this.pipe;
    const ep = this.epOut;
    if (pipe === null || ep === null) {
      throw new Error('USB 管道未打开');
    }
    let sent = 0;
    while (sent < data.length) {
      const part = sent === 0 ? data : data.subarray(sent);
      let n = -1;
      try {
        n = await usbManager.bulkTransfer(pipe, ep, part, timeoutMs);
      } catch (e) {
        throw new Error('USB 批量写出异常: ' + (e as Error).message);
      }
      if (n < 0) {
        throw new Error(`USB 批量写出失败（bulkTransfer=${n}）`);
      }
      if (n === 0) {
        throw new Error('USB 批量写出返回 0 字节');
      }
      sent += n;
    }
  }

  private async bulkInExact(length: number, timeoutMs: number): Promise<Uint8Array> {
    const pipe = this.pipe;
    const ep = this.epIn;
    if (pipe === null || ep === null) {
      throw new Error('USB 管道未打开');
    }
    if (length <= 0) {
      return new Uint8Array(0);
    }
    const out = new Uint8Array(length);
    let got = 0;
    while (got < length) {
      const buf = new Uint8Array(length - got);
      let n = -1;
      try {
        n = await usbManager.bulkTransfer(pipe, ep, buf, timeoutMs);
      } catch (e) {
        throw new Error('USB 批量读入异常: ' + (e as Error).message);
      }
      if (n < 0) {
        throw new Error(`USB 批量读入失败（bulkTransfer=${n}）`);
      }
      if (n === 0) {
        throw new Error('USB 批量读入返回 0 字节');
      }
      for (let i = 0; i < n; i++) {
        out[got + i] = buf[i];
      }
      got += n;
    }
    return out;
  }

  private buildCbw(tag: number, dataLen: number, flags: number, cdb: Uint8Array): Uint8Array {
    const cbw = new Uint8Array(31);
    const dv = new DataView(cbw.buffer);
    dv.setUint32(0, 0x43425355, true); // 'USBC'
    dv.setUint32(4, tag >>> 0, true);
    dv.setUint32(8, dataLen >>> 0, true);
    cbw[12] = flags & 0xFF;
    cbw[13] = 0; // LUN 0
    const cdbLen = Math.min(16, cdb.length);
    cbw[14] = cdbLen;
    for (let i = 0; i < cdbLen; i++) {
      cbw[15 + i] = cdb[i];
    }
    return cbw;
  }

  private checkCsw(csw: Uint8Array, tag: number): void {
    if (csw.length < 13) {
      throw new Error('CSW 长度异常');
    }
    const dv = new DataView(csw.buffer, csw.byteOffset, csw.byteLength);
    const sig = dv.getUint32(0, true) >>> 0;
    const cswTag = dv.getUint32(4, true) >>> 0;
    const residue = dv.getUint32(8, true) >>> 0;
    const status = csw[12] & 0xFF;
    if (sig !== 0x53425355) {
      throw new Error(`CSW 签名错误: 0x${sig.toString(16)}`);
    }
    if (cswTag !== (tag >>> 0)) {
      throw new Error(`CSW 标签不匹配: 期望 ${tag}，实际 ${cswTag}`);
    }
    if (status !== 0) {
      throw new Error(`SCSI 命令失败（CSW status=${status}, residue=${residue}）`);
    }
    if (residue !== 0) {
      throw new Error(`SCSI 数据传输不完整（CSW residue=${residue}），设备未接收或返回预期长度，拒绝继续`);
    }
  }

  private async scsiCommand(cdb: Uint8Array, flags: number, dataOut: Uint8Array | null,
    dataInLen: number, timeoutMs: number): Promise<Uint8Array> {
    const tag = this.tag;
    this.tag = (tag + 1) >>> 0;
    if (this.tag === 0) {
      this.tag = 1;
    }
    const dataOutLen = dataOut === null ? 0 : dataOut.length;
    const totalData = (flags & 0x80) !== 0 ? dataInLen : dataOutLen;
    const cbw = this.buildCbw(tag, totalData, flags, cdb);
    await this.bulkOut(cbw, 5000);
    let inData = new Uint8Array(0);
    if ((flags & 0x80) !== 0) {
      if (dataInLen > 0) {
        inData = await this.bulkInExact(dataInLen, timeoutMs);
      }
    } else if (dataOut !== null && dataOutLen > 0) {
      let offset = 0;
      while (offset < dataOutLen) {
        const end = Math.min(dataOutLen, offset + SCSI_TRANSFER_MAX_BYTES);
        const chunk = offset === 0 && end === dataOutLen ? dataOut : dataOut.subarray(offset, end);
        await this.bulkOut(chunk, timeoutMs);
        offset = end;
      }
    }
    const csw = await this.bulkInExact(13, timeoutMs);
    this.checkCsw(csw, tag);
    return inData;
  }

  private async waitUnitReady(log: LogCallback): Promise<void> {
    let lastErr = '';
    for (let attempt = 1; attempt <= 10; attempt++) {
      const cdb = new Uint8Array(10);
      cdb[0] = 0x00; // TEST UNIT READY
      try {
        await this.scsiCommand(cdb, 0x00, null, 0, 5000);
        return;
      } catch (e) {
        lastErr = (e as Error).message;
        log(`TEST UNIT READY 未就绪（${attempt}/10），等待 400ms`);
        await delay(400);
      }
    }
    throw new Error('U 盘未就绪: ' + lastErr);
  }

  private async probe(log: LogCallback): Promise<ProbeInfo> {
    // INQUIRY
    const inqCdb = new Uint8Array(10);
    inqCdb[0] = 0x12;
    inqCdb[4] = 36;
    const inq = await this.scsiCommand(inqCdb, 0x80, null, 36, 5000);
    const pType = inq[0] & 0x1F;
    const vendor = asciiTrim(inq, 8, 8);
    const product = asciiTrim(inq, 16, 16);
    log(`INQUIRY: type=0x${pType.toString(16)} vendor="${vendor}" product="${product}"`);
    if (pType !== 0x00) {
      throw new Error(`设备不是直接访问块设备（INQUIRY type=0x${pType.toString(16)}），拒绝写入`);
    }

    // READ CAPACITY(10)
    const capCdb = new Uint8Array(10);
    capCdb[0] = 0x25;
    const cap = await this.scsiCommand(capCdb, 0x80, null, 8, 5000);
    const dv = new DataView(cap.buffer, cap.byteOffset, cap.byteLength);
    const lastLba = dv.getUint32(0, false) >>> 0;
    const blockSize = dv.getUint32(4, false) >>> 0;
    if (lastLba === 0xFFFFFFFF) {
      throw new Error('U 盘容量超过 READ CAPACITY(10) 上限（>2 TiB），当前版本不支持');
    }
    if (blockSize !== 512) {
      throw new Error(`仅支持 512 字节扇区设备，当前设备块大小 ${blockSize}`);
    }
    const capacityBytes = (lastLba + 1) * blockSize;
    log(`READ CAPACITY(10): 最后 LBA=${lastLba}，扇区=${blockSize}，容量=${capacityBytes} bytes`);
    if (capacityBytes < 4 * 1024 * 1024 * 1024) {
      throw new Error(`U 盘容量小于 4 GiB（${capacityBytes} bytes），不适合作为安装盘`);
    }
    const probe: ProbeInfo = {
      vendor: vendor,
      product: product,
      capacityBytes: capacityBytes,
      blockSize: blockSize
    };
    return probe;
  }

  private async write10(lba: number, blocks: number, data: Uint8Array): Promise<void> {
    const cdb = new Uint8Array(10);
    cdb[0] = 0x2A; // WRITE(10)
    cdb[2] = (lba >>> 24) & 0xFF;
    cdb[3] = (lba >>> 16) & 0xFF;
    cdb[4] = (lba >>> 8) & 0xFF;
    cdb[5] = lba & 0xFF;
    cdb[7] = (blocks >>> 8) & 0xFF;
    cdb[8] = blocks & 0xFF;
    await this.scsiCommand(cdb, 0x00, data, 0, 20000);
  }

  private async read10(lba: number, blocks: number): Promise<Uint8Array> {
    const cdb = new Uint8Array(10);
    cdb[0] = 0x28; // READ(10)
    cdb[2] = (lba >>> 24) & 0xFF;
    cdb[3] = (lba >>> 16) & 0xFF;
    cdb[4] = (lba >>> 8) & 0xFF;
    cdb[5] = lba & 0xFF;
    cdb[7] = (blocks >>> 8) & 0xFF;
    cdb[8] = blocks & 0xFF;
    return await this.scsiCommand(cdb, 0x80, null, blocks * 512, 20000);
  }

  private async synchronizeCache10(): Promise<void> {
    const cdb = new Uint8Array(10);
    cdb[0] = 0x35; // SYNCHRONIZE CACHE(10)
    await this.scsiCommand(cdb, 0x00, null, 0, 120000);
  }

  async writeImage(opts: WriteOptions): Promise<string> {
    if (!this.isOpen) {
      throw new Error('USB 设备尚未打开');
    }
    if (opts.imageSize <= 0 || opts.imageSize % 512 !== 0) {
      throw new Error(`镜像大小无效（${opts.imageSize}）；必须为 512 字节扇区的正整数倍`);
    }
    if (this.capacityBytes <= 0 || opts.imageSize > this.capacityBytes) {
      throw new Error(`镜像（${opts.imageSize} B）大于 U 盘容量（${this.capacityBytes} B），拒绝写入`);
    }
    const expectedSha = opts.expectedSha.trim().toLowerCase();
    if (!isValidSha256Hex(expectedSha)) {
      throw new Error('缺少有效的 64 位 SHA-256 校验值，拒绝写入');
    }
    const file = fs.openSync(opts.imageUri, fs.OpenMode.READ_ONLY);
    const fd = file.fd;
    try {
      const stat = fs.statSync(fd);
      if (stat.size !== opts.imageSize) {
        throw new Error(`镜像文件大小在确认后发生变化（确认 ${opts.imageSize}，当前 ${stat.size}）`);
      }
      const totalSectors = opts.imageSize / 512;
      const sectorsPerChunk = SCSI_TRANSFER_MAX_BYTES / 512; // 256 sectors = 128 KiB
      const sourceMd = cryptoFramework.createMd('SHA256');
      let lba = 0;
      let lastPercent = -1;
      let nextLogPercent = 10;
      opts.onProgress(0, '正在以 DD raw 模式写入 U 盘…');
      while (lba < totalSectors) {
        const blocks = Math.min(sectorsPerChunk, totalSectors - lba);
        const bytes = blocks * 512;
        const ab = new ArrayBuffer(bytes);
        // fileIo.readSync 允许短读（例如分块/跨页读取只返回一部分）；旧实现只调用一次并要求
        // n === bytes，会把合法镜像误判为“读取镜像失败”。这里循环读满当前块，保留短读次数。
        // ReadOptions.offset/length 只控制文件侧，不提供缓冲区偏移，因此短读时先读临时缓冲再拷入目标位置。
        let got = 0;
        let shortReads = 0;
        while (got < bytes) {
          const remain = bytes - got;
          const part = new ArrayBuffer(remain);
          const nr = fs.readSync(fd, part, { offset: lba * 512 + got, length: remain });
          if (nr <= 0) {
            throw new Error(`读取镜像失败（LBA ${lba}，已读 ${got}/${bytes} 字节，readSync=${nr}）`);
          }
          const copyLen = Math.min(nr, remain);
          if (copyLen < remain) {
            shortReads++;
          }
          new Uint8Array(ab, got, copyLen).set(new Uint8Array(part, 0, copyLen));
          got += copyLen;
        }
        if (shortReads > 0) {
          opts.onLog(`镜像读取出现 ${shortReads} 次短读，已循环补齐（LBA ${lba}，${bytes} 字节）`);
        }
        const chunk = new Uint8Array(ab, 0, bytes);
        const srcBlob: cryptoFramework.DataBlob = { data: chunk };
        sourceMd.updateSync(srcBlob);
        await this.write10(lba, blocks, chunk);
        lba += blocks;
        const percent = Math.floor(lba * 100 / totalSectors);
        if (percent !== lastPercent) {
          lastPercent = percent;
          opts.onProgress(percent, `正在写入（DD raw） ${percent}%`);
          if (percent >= nextLogPercent) {
            opts.onLog(`写入进度 ${nextLogPercent}%`);
            nextLogPercent += 10;
          }
        }
      }
      const sourceDigest = sourceMd.digestSync();
      const sourceSha = bytesToHex(sourceDigest.data);
      if (sourceSha !== expectedSha) {
        throw new Error(`镜像内容在写入过程中与校验值不一致（文件可能在校验后被修改）\n期望: ${expectedSha}\n实际: ${sourceSha}`);
      }
      opts.onLog(`源镜像写入期间 SHA-256 复核通过: ${sourceSha}`);
      opts.onProgress(100, '正在刷新设备缓存（SYNCHRONIZE CACHE）…');
      await this.synchronizeCache10();
      opts.onLog('SYNCHRONIZE CACHE 完成，数据已落盘');

      let readbackSha = '';
      if (opts.verify) {
        opts.onLog('开始读回校验（FULL READBACK + SHA-256）…');
        const md = cryptoFramework.createMd('SHA256');
        let readLba = 0;
        let verifyLastPercent = -1;
        let verifyNextLog = 10;
        while (readLba < totalSectors) {
          const blocks = Math.min(sectorsPerChunk, totalSectors - readLba);
          const chunk = await this.read10(readLba, blocks);
          const blob: cryptoFramework.DataBlob = { data: chunk };
          md.updateSync(blob);
          readLba += blocks;
          const percent = Math.floor(readLba * 100 / totalSectors);
          if (percent !== verifyLastPercent) {
            verifyLastPercent = percent;
            opts.onProgress(percent, `读回校验（SHA-256） ${percent}%`);
            if (percent >= verifyNextLog) {
              opts.onLog(`读回校验进度 ${verifyNextLog}%`);
              verifyNextLog += 10;
            }
          }
        }
        const digest = md.digestSync();
        readbackSha = bytesToHex(digest.data);
        if (readbackSha !== expectedSha) {
          throw new Error(`读回校验不一致\n期望: ${expectedSha}\n读回: ${readbackSha}`);
        }
        opts.onLog(`读回校验通过: SHA-256 ${readbackSha}`);
      }
      return readbackSha;
    } finally {
      fs.closeSync(fd);
    }
  }
}