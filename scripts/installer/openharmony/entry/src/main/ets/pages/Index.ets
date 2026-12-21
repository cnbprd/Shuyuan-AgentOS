import { common } from '@kit.AbilityKit';
import { usbManager } from '@kit.BasicServicesKit';
import { picker } from '@kit.CoreFileKit';
import { promptAction } from '@kit.ArkUI';
import { ImageInfo, verifyImage } from '../common/ImageVerifier';
import { UsbDiskInfo, UsbBotWriter, ProbeInfo, scanUsbDisks } from '../common/UsbBotWriter';

@CustomDialog
struct InstallTokenDialog {
  controller?: CustomDialogController
  targetSummary: string = ''
  onConfirm: (token: string) => void = () => {
  }
  @State tokenText: string = ''
  @State errorText: string = ''

  build() {
    Column({ space: 12 }) {
      Text('输入 INSTALL 解锁写入')
        .fontSize(18)
        .fontWeight(FontWeight.Bold)
        .fontColor('#F5F2E9')
        .width('100%')
      Text(this.targetSummary)
        .fontSize(12)
        .lineHeight(18)
        .fontColor('#B9C4CC')
        .width('100%')
      Text('请输入大写 INSTALL 后确认；其他任意输入都会取消写入。')
        .fontSize(12)
        .fontColor('#8C969F')
        .width('100%')
      TextInput({ placeholder: '输入大写 INSTALL', text: this.tokenText })
        .height(42)
        .fontSize(15)
        .fontColor('#F5F2E9')
        .placeholderColor('#5F6B76')
        .backgroundColor('#11161C')
        .borderRadius(10)
        .border({ width: 1, color: this.errorText.length > 0 ? '#FF8A8A' : '#28313A' })
        .onChange((value: string) => {
          this.tokenText = value;
          this.errorText = '';
        })
      if (this.errorText.length > 0) {
        Text(this.errorText)
          .fontSize(12)
          .fontColor('#FF8A8A')
          .width('100%')
      }
      Row({ space: 10 }) {
        Button('取消')
          .layoutWeight(1)
          .height(42)
          .fontSize(14)
          .fontColor('#DDE5EA')
          .backgroundColor('#1A222B')
          .borderRadius(10)
          .onClick(() => {
            this.controller?.close();
          })
        Button('确认并开始写入')
          .layoutWeight(1.4)
          .height(42)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor('#FFFFFF')
          .backgroundColor('#C0392B')
          .borderRadius(10)
          .onClick(() => {
            if (this.tokenText === 'INSTALL') {
              this.controller?.close();
              this.onConfirm(this.tokenText);
            } else {
              this.errorText = '确认词必须是大写 INSTALL';
            }
          })
      }
      .width('100%')
    }
    .width('90%')
    .padding(20)
    .backgroundColor('#0E1318')
    .borderRadius(16)
    .border({ width: 1, color: '#28313A' })
  }
}

@Entry
@Component
struct Index {
  private readonly bg: string = '#07090C';
  private readonly panel: string = '#0E1318';
  private readonly panel2: string = '#11161C';
  private readonly line: string = '#232B33';
  private readonly ink: string = '#F5F2E9';
  private readonly muted: string = '#8C969F';
  private readonly cyan: string = '#8FD8D2';
  private readonly okColor: string = '#8CE99A';
  private readonly danger: string = '#FF8A8A';

  @State warningAcknowledged: boolean = false;
  @State imageUri: string = '';
  @State imageName: string = '';
  @State imageSize: number = 0;
  @State imageSha: string = '';
  @State expectedSha: string = '';
  @State imageOk: boolean = false;
  @State imageStatus: string = '尚未选择镜像';
  @State verifyingImage: boolean = false;
  @State verifyPercent: number = 0;

  @State disks: UsbDiskInfo[] = [];
  @State selectedKey: string = '';
  @State selectedTitle: string = '';
  @State selectedDetail: string = '';
  @State scanning: boolean = false;
  @State verifyAfterWrite: boolean = true;

  @State busy: boolean = false;
  @State percent: number = 0;
  @State stage: string = '就绪';
  @State logs: string[] = [];
  @State resultOk: boolean = false;
  @State resultText: string = '';

  private tokenDialogController: CustomDialogController | null = null;

  aboutToAppear(): void {
    this.addLog('枢元 OS 安装 U 盘制作工具（OpenHarmony）v2.1.1 已启动');
    setTimeout(() => {
      this.showStartupWarning();
    }, 150);
    this.refreshDisks(false);
  }

  showStartupWarning(): void {
    AlertDialog.show({
      title: '启动警告',
      message: '本工具将使用 GPT + UEFI (non-CSM) + DD raw 模式，把枢元 OS 安装镜像直接写入整块 U 盘。\n\n写入会彻底清空 U 盘上的所有分区与数据，且不可恢复。\n请先备份 U 盘中的重要文件。\n\n上机启动前请确认（龙芯 3A6000 主板固件）：\n• 关闭 Secure Boot（安全启动）——当前安装镜像未签名\n• 关闭 CSM（兼容模式），启动模式设为 UEFI only\n• 启动菜单选择带 UEFI: 前缀的 U 盘',
      primaryButton: {
        value: '退出工具',
        action: () => {
          this.exitApp();
        }
      },
      secondaryButton: {
        value: '我已了解，继续使用',
        action: () => {
          this.warningAcknowledged = true;
          this.addLog('用户已确认启动警告');
        }
      },
      autoCancel: false
    });
  }

  exitApp(): void {
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      ctx.terminateSelf();
    } catch (e) {
      this.addLog('退出应用失败: ' + (e as Error).message);
    }
  }

  addLog(line: string): void {
    const d = new Date();
    const hh = d.getHours().toString().padStart(2, '0');
    const mm = d.getMinutes().toString().padStart(2, '0');
    const ss = d.getSeconds().toString().padStart(2, '0');
    const next = this.logs.slice();
    next.push(`[${hh}:${mm}:${ss}] ${line}`);
    if (next.length > 200) {
      next.splice(0, next.length - 200);
    }
    this.logs = next;
  }

  showError(title: string, message: string): void {
    AlertDialog.show({
      title: title,
      message: message,
      confirm: {
        value: '知道了',
        action: () => {
        }
      }
    });
  }

  formatGiB(bytes: number): string {
    return (bytes / 1073741824).toFixed(2) + ' GiB';
  }

  shortSha(sha: string): string {
    if (sha.length <= 16) {
      return sha;
    }
    return sha.substring(0, 8) + '…' + sha.substring(sha.length - 8);
  }

  basenameOfUri(uri: string): string {
    const idx = uri.lastIndexOf('/');
    if (idx >= 0 && idx + 1 < uri.length) {
      return uri.substring(idx + 1);
    }
    return uri;
  }

  async chooseImage(): Promise<void> {
    if (this.busy || this.verifyingImage) {
      return;
    }
    try {
      const ctx = getContext(this) as common.UIAbilityContext;
      const docPicker = new picker.DocumentViewPicker(ctx);
      const opts = new picker.DocumentSelectOptions();
      opts.maxSelectNumber = 1;
      opts.fileSuffixFilters = ['枢元安装镜像 (*.img)|.img', '所有文件 (*.*)|.*'];
      const uris: string[] = await docPicker.select(opts);
      if (uris.length === 0) {
        return;
      }
      this.imageUri = uris[0];
      this.imageName = this.basenameOfUri(this.imageUri);
      this.imageOk = false;
      this.imageSha = '';
      this.imageSize = 0;
      this.imageStatus = '已选择，正在校验…';
      this.addLog('选择镜像: ' + this.imageName);
      await this.validateImage();
    } catch (e) {
      const msg = (e as Error).message;
      this.addLog('选择镜像未完成: ' + msg);
    }
  }

  async validateImage(): Promise<void> {
    if (this.verifyingImage || this.busy) {
      return;
    }
    if (this.imageUri.length === 0) {
      promptAction.showToast({ message: '请先选择安装镜像 (.img)' });
      return;
    }
    const expectedAtStart = this.expectedSha.trim().toLowerCase();
    if (expectedAtStart.length > 0) {
      let valid = expectedAtStart.length === 64;
      for (let i = 0; valid && i < expectedAtStart.length; i++) {
        const c = expectedAtStart.charAt(i);
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) {
          valid = false;
        }
      }
      if (!valid) {
        this.imageOk = false;
        this.imageStatus = '期望 SHA-256 格式无效（需 64 位十六进制）';
        this.showError('期望 SHA-256 格式无效', '请输入 64 位十六进制 SHA-256，或清空该输入框。');
        return;
      }
    }
    const uriAtStart = this.imageUri;
    this.verifyingImage = true;
    this.imageOk = false;
    this.verifyPercent = 0;
    this.imageStatus = '正在校验镜像…';
    try {
      const info: ImageInfo = await verifyImage(uriAtStart, expectedAtStart,
        (percent: number, stageText: string) => {
          this.verifyPercent = percent;
          this.imageStatus = `${stageText} ${percent}%`;
        });
      // 校验是异步的：期间用户若改了期望 SHA-256 或镜像路径，旧校验结果必须作废。
      // 旧实现在完成回调里直接置 imageOk=true，会把“用旧期望值算出的通过”显示成
      // 对新期望值也已通过，开始按钮被错误放行。
      if (this.imageUri !== uriAtStart || this.expectedSha.trim().toLowerCase() !== expectedAtStart) {
        this.imageOk = false;
        this.imageSha = '';
        this.imageSize = 0;
        this.imageStatus = '镜像或期望 SHA-256 在校验期间已修改，请重新校验';
        this.addLog('镜像或期望 SHA-256 在校验期间发生变化，丢弃本次校验结果');
        return;
      }
      this.imageSize = info.size;
      this.imageSha = info.sha256;
      this.imageOk = true;
      this.imageStatus = `校验通过 · ${this.formatGiB(info.size)} · GPT/CRC32/p1 EF00 正常`;
      this.addLog(`镜像校验通过: ${info.size} bytes，${info.totalSectors} 扇区`);
      this.addLog(`镜像 SHA-256: ${info.sha256}`);
      promptAction.showToast({ message: '镜像校验通过' });
    } catch (e) {
      const msg = (e as Error).message;
      this.imageOk = false;
      this.imageStatus = '校验失败: ' + msg;
      this.addLog('镜像校验失败: ' + msg);
      this.showError('镜像校验失败', msg);
    } finally {
      this.verifyingImage = false;
    }
  }

  refreshDisks(showToast: boolean): void {
    if (this.busy) {
      return;
    }
    this.scanning = true;
    const list = scanUsbDisks();
    this.disks = list;
    let stillThere = false;
    for (let i = 0; i < list.length; i++) {
      if (list[i].key === this.selectedKey) {
        stillThere = true;
        this.selectedTitle = list[i].title;
        this.selectedDetail = list[i].detail;
        break;
      }
    }
    if (!stillThere) {
      this.selectedKey = '';
      this.selectedTitle = '';
      this.selectedDetail = '';
    }
    this.scanning = false;
    this.addLog(`扫描 USB Mass Storage (BOT) 设备：发现 ${list.length} 个`);
    if (showToast) {
      promptAction.showToast({ message: list.length > 0 ? `发现 ${list.length} 个 USB 存储设备` : '未发现 USB 存储设备' });
    }
  }

  selectDisk(info: UsbDiskInfo): void {
    if (this.busy) {
      return;
    }
    this.selectedKey = info.key;
    this.selectedTitle = info.title;
    this.selectedDetail = info.detail;
    this.addLog(`选择目标 U 盘: ${info.title}（${info.detail}）`);
  }

  buildSummary(): string {
    const verifyText = this.verifyAfterWrite ? '开启（写后读回 SHA-256）' : '关闭（不推荐）';
    return `目标整盘：${this.selectedTitle}\n${this.selectedDetail}\n\n` +
      `镜像：${this.imageName}\n大小：${this.formatGiB(this.imageSize)}（${this.imageSize} bytes）\n` +
      `SHA-256：${this.imageSha}\n\n模式：GPT + UEFI (non-CSM) + DD raw\n读回校验：${verifyText}\n上机启动提示：3A6000 关闭 Secure Boot 与 CSM（UEFI only），启动菜单选带 UEFI: 前缀的 U 盘`;
  }

  onStartClick(): void {
    if (this.busy || this.verifyingImage) {
      return;
    }
    if (!this.warningAcknowledged) {
      this.showError('尚未确认警告', '请先阅读启动警告并选择“我已了解，继续使用”。');
      this.showStartupWarning();
      return;
    }
    if (this.imageUri.length === 0) {
      this.showError('未选择镜像', '请先选择枢元 OS 安装镜像 shuyuan-install-usb.img。');
      return;
    }
    if (!this.imageOk) {
      this.showError('镜像尚未通过校验', '请先点击“重新校验”并通过镜像校验。');
      return;
    }
    if (this.selectedKey.length === 0) {
      this.showError('未选择 U 盘', '请通过 OTG 插入 U 盘，点击“刷新 USB 设备”，然后选择目标整盘。');
      return;
    }
    AlertDialog.show({
      title: '写入前再次提醒',
      message: `${this.buildSummary()}\n\n点击“继续写入”后将彻底清空该 U 盘，且不可恢复。`,
      primaryButton: {
        value: '取消',
        action: () => {
          this.addLog('用户在写入前提醒弹窗选择取消');
        }
      },
      secondaryButton: {
        value: '继续写入（清空该 U 盘）',
        action: () => {
          this.openTokenDialog();
        }
      },
      autoCancel: false
    });
  }

  openTokenDialog(): void {
    const summary = `目标：${this.selectedTitle}\n${this.selectedDetail}\n镜像：${this.imageName}（${this.formatGiB(this.imageSize)}）\n模式：GPT + UEFI + DD raw`;
    this.tokenDialogController = new CustomDialogController({
      builder: InstallTokenDialog({
        targetSummary: summary,
        onConfirm: (token: string) => {
          this.beginWrite(token);
        }
      }),
      autoCancel: false,
      customStyle: true,
      alignment: DialogAlignment.Center
    });
    this.tokenDialogController.open();
  }

  findSelectedDisk(): UsbDiskInfo | null {
    for (let i = 0; i < this.disks.length; i++) {
      if (this.disks[i].key === this.selectedKey) {
        return this.disks[i];
      }
    }
    return null;
  }

  beginWrite(token: string): void {
    if (token !== 'INSTALL') {
      this.addLog('确认词不正确，已取消写入');
      return;
    }
    this.performWrite();
  }

  async performWrite(): Promise<void> {
    if (this.busy) {
      return;
    }
    const disk = this.findSelectedDisk();
    if (disk === null) {
      this.showError('U 盘已不在线', '目标 U 盘已断开，请重新插入并刷新设备。');
      return;
    }
    this.busy = true;
    this.percent = 0;
    this.stage = '准备写入…';
    this.logs = [];
    this.resultOk = false;
    this.resultText = '';
    this.addLog('用户输入 INSTALL 确认，开始写入');
    const writer = new UsbBotWriter();
    try {
      this.stage = '请求 USB 权限并探测设备…';
      const probe: ProbeInfo = await writer.open(disk.device, (line: string) => {
        this.addLog(line);
      });
      this.addLog(`设备: ${probe.vendor} ${probe.product} · 容量 ${this.formatGiB(probe.capacityBytes)} · 块大小 ${probe.blockSize}`);
      if (probe.capacityBytes < this.imageSize) {
        throw new Error(`镜像（${this.formatGiB(this.imageSize)}）大于 U 盘容量（${this.formatGiB(probe.capacityBytes)}），无法写入`);
      }
      const verifyFlag = this.verifyAfterWrite;
      this.addLog(verifyFlag ? '写后读回校验：开启' : '写后读回校验：关闭');
      await writer.writeImage({
        imageUri: this.imageUri,
        imageSize: this.imageSize,
        expectedSha: this.imageSha,
        verify: verifyFlag,
        onProgress: (percent: number, stageText: string) => {
          this.percent = percent;
          this.stage = stageText;
        },
        onLog: (line: string) => {
          this.addLog(line);
        }
      });
      this.resultOk = true;
      this.percent = 100;
      this.stage = '制作完成';
      this.resultText = '制作完成 ✓ 请等待系统卸载 U 盘后安全拔出。\n在龙芯 3A6000 上关闭 Secure Boot / CSM，开机选择带 UEFI: 前缀的 U 盘启动。';
      this.addLog('制作完成：请在 3A6000 上选择带 UEFI: 前缀的 U 盘启动');
      promptAction.showToast({ message: '制作完成' });
    } catch (e) {
      const msg = (e as Error).message;
      this.resultOk = false;
      this.stage = '写入失败';
      this.resultText = msg;
      this.addLog('FAIL ' + msg);
      this.showError('写入失败', msg);
    } finally {
      await writer.close();
      this.addLog('已释放 USB 接口并关闭管道');
      this.busy = false;
    }
  }

  @Builder
  SectionHeader(indexText: string, title: string, hint: string) {
    Row({ space: 8 }) {
      Text(indexText)
        .fontSize(11)
        .fontWeight(FontWeight.Bold)
        .fontColor('#0B0F14')
        .backgroundColor('#8FD8D2')
        .borderRadius(6)
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      Text(title)
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor('#F5F2E9')
      Blank()
      if (hint.length > 0) {
        Text(hint)
          .fontSize(11)
          .fontColor('#8C969F')
      }
    }
    .width('100%')
    .margin({ bottom: 10 })
  }

  @Builder
  KeyValue(label: string, value: string, valueColor: string) {
    Row({ space: 8 }) {
      Text(label)
        .fontSize(12)
        .fontColor('#8C969F')
        .width(72)
      Text(value)
        .fontSize(12)
        .fontColor(valueColor)
        .layoutWeight(1)
        .wordBreak(WordBreak.BREAK_ALL)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }

  @Builder
  ActionButton(label: string, enabled: boolean, bgColor: string, textColor: string, onClickAction: () => void) {
    Button(label)
      .height(38)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(textColor)
      .backgroundColor(bgColor)
      .borderRadius(10)
      .enabled(enabled)
      .opacity(enabled ? 1.0 : 0.45)
      .onClick(() => {
        onClickAction();
      })
  }

  build() {
    Column() {
      // Header
      Row({ space: 10 }) {
        Image($r('app.media.logo_a3'))
          .width(38)
          .height(38)
          .objectFit(ImageFit.Contain)
          .borderRadius(10)
          .backgroundColor('#10151A')
        Column({ space: 2 }) {
          Text('枢元 OS 安装 U 盘制作工具')
            .fontSize(17)
            .fontWeight(FontWeight.Bold)
            .fontColor(this.ink)
          Text('OpenHarmony 版 v2.1.1 · GPT + UEFI (non-CSM) + DD raw')
            .fontSize(11)
            .fontColor(this.muted)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 10, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          // Warning banner
          Column({ space: 4 }) {
            Text('⚠ 写入会彻底清空整块 U 盘的所有分区与数据，且不可恢复')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor('#FFD48A')
              .width('100%')
            Text('仅处理 USB Mass Storage (BOT) 整盘；UASP-only 设备不支持。手机需用 OTG 连接 U 盘，容量至少 4 GiB（建议 16 GB 及以上）。')
              .fontSize(11)
              .lineHeight(16)
              .fontColor('#B9A27A')
              .width('100%')
          }
          .width('100%')
          .padding(12)
          .backgroundColor('#1B1710')
          .borderRadius(12)
          .border({ width: 1, color: '#4A3B22' })

          // Card 1: image
          Column() {
            this.SectionHeader('1', '安装镜像', 'shuyuan-install-usb.img')
            if (this.imageUri.length === 0) {
              Text('尚未选择镜像。镜像必须在手机上可读（例如下载目录）。')
                .fontSize(12)
                .fontColor(this.muted)
                .width('100%')
                .margin({ bottom: 10 })
            } else {
              this.KeyValue('文件', this.imageName, this.ink)
              if (this.imageSize > 0) {
                this.KeyValue('大小', `${this.formatGiB(this.imageSize)}（${this.imageSize} bytes）`, this.ink)
              }
              if (this.imageSha.length > 0) {
                this.KeyValue('SHA-256', this.imageSha, this.ink)
              }
              this.KeyValue('状态', this.imageStatus, this.imageOk ? this.okColor : (this.verifyingImage ? this.cyan : this.danger))
              if (this.verifyingImage) {
                Progress({ value: this.verifyPercent, total: 100, type: ProgressType.Linear })
                  .width('100%')
                  .height(4)
                  .color(this.cyan)
                  .backgroundColor('#1B232C')
                  .margin({ top: 6, bottom: 4 })
              }
              Row().width('100%').height(1).backgroundColor(this.line).margin({ top: 8, bottom: 8 })
            }
            TextInput({ placeholder: '期望 SHA-256（可选，粘贴 .sha256 的 64 位十六进制）', text: this.expectedSha })
              .height(38)
              .fontSize(12)
              .fontColor(this.ink)
              .placeholderColor('#5F6B76')
              .backgroundColor(this.panel2)
              .borderRadius(10)
              .border({ width: 1, color: this.line })
              .margin({ bottom: 8 })
              .enabled(!this.busy && !this.verifyingImage)
              .onChange((value: string) => {
                this.expectedSha = value;
                if (this.imageOk) {
                  this.imageOk = false;
                  this.imageStatus = '期望 SHA-256 已修改，请重新校验';
                }
              })
            Row({ space: 8 }) {
              this.ActionButton(this.imageUri.length === 0 ? '选择安装镜像' : '重新选择镜像',
                !this.busy && !this.verifyingImage, '#1D5C63', '#E8FFFC', () => {
                  this.chooseImage();
                })
              this.ActionButton(this.verifyingImage ? '校验中…' : '重新校验',
                this.imageUri.length > 0 && !this.busy && !this.verifyingImage, '#1A222B', '#DDE5EA', () => {
                  this.validateImage();
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.panel)
          .borderRadius(14)
          .border({ width: 1, color: this.line })

          // Card 2: USB disk
          Column() {
            Row({ space: 8 }) {
              this.SectionHeader('2', '目标 U 盘', '')
              Blank()
              Button(this.scanning ? '扫描中…' : '刷新 USB 设备')
                .height(30)
                .fontSize(12)
                .fontColor('#DDE5EA')
                .backgroundColor('#1A222B')
                .borderRadius(8)
                .margin({ bottom: 10 })
                .enabled(!this.busy && !this.scanning)
                .onClick(() => {
                  this.refreshDisks(true);
                })
            }
            .width('100%')
            if (this.disks.length === 0) {
              Text('未发现 USB Mass Storage (BOT) 设备。\n请用 OTG 线连接 U 盘（≥4 GiB）后点击“刷新 USB 设备”。')
                .fontSize(12)
                .lineHeight(18)
                .fontColor(this.muted)
                .width('100%')
            } else {
              Column({ space: 6 }) {
                ForEach(this.disks, (item: UsbDiskInfo) => {
                  Row({ space: 8 }) {
                    Text(this.selectedKey === item.key ? '●' : '○')
                      .fontSize(14)
                      .fontColor(this.selectedKey === item.key ? this.cyan : '#5F6B76')
                    Column({ space: 2 }) {
                      Text(item.title)
                        .fontSize(13)
                        .fontWeight(FontWeight.Medium)
                        .fontColor(this.ink)
                        .width('100%')
                      Text(item.detail)
                        .fontSize(11)
                        .fontColor(this.muted)
                        .width('100%')
                    }
                    .alignItems(HorizontalAlign.Start)
                    .layoutWeight(1)
                  }
                  .width('100%')
                  .padding(10)
                  .backgroundColor(this.selectedKey === item.key ? '#14252A' : this.panel2)
                  .borderRadius(10)
                  .border({ width: 1, color: this.selectedKey === item.key ? '#2F7F86' : this.line })
                  .onClick(() => {
                    this.selectDisk(item);
                  })
                }, (item: UsbDiskInfo) => item.key)
              }
              .width('100%')
            }
            if (this.selectedKey.length > 0) {
              Row().width('100%').height(1).backgroundColor(this.line).margin({ top: 8, bottom: 8 })
              this.KeyValue('已选择', `${this.selectedTitle}（${this.selectedDetail}）`, this.cyan)
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.panel)
          .borderRadius(14)
          .border({ width: 1, color: this.line })

          // Card 3: settings
          Column() {
            this.SectionHeader('3', '写入设置', '固定参数')
            this.KeyValue('模式', 'GPT + UEFI (non-CSM) + DD raw 镜像', this.ink)
            this.KeyValue('分区表', 'GPT，p1 = EFI System (EF00)，主/备份头 CRC32 已校验', this.ink)
            Row({ space: 8 }) {
              Column({ space: 2 }) {
                Text('写入后读回校验（SHA-256）')
                  .fontSize(13)
                  .fontColor(this.ink)
                Text('完成后整盘读回并计算 SHA-256，与镜像比对；关闭可明显缩短时间但降低可靠性')
                  .fontSize(11)
                  .lineHeight(16)
                  .fontColor(this.muted)
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.verifyAfterWrite })
                .selectedColor('#1D8F8F')
                .enabled(!this.busy)
                .onChange((isOn: boolean) => {
                  this.verifyAfterWrite = isOn;
                })
            }
            .width('100%')
            .margin({ top: 8 })
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.panel)
          .borderRadius(14)
          .border({ width: 1, color: this.line })

          // Start button
          Button(this.busy ? '正在制作安装 U 盘…' : '开始制作安装 U 盘')
            .width('100%')
            .height(48)
            .fontSize(16)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
            .backgroundColor(this.busy ? '#4A3535' : '#C0392B')
            .borderRadius(12)
            .enabled(!this.busy && !this.verifyingImage)
            .opacity((!this.busy && !this.verifyingImage) ? 1.0 : 0.6)
            .onClick(() => {
              this.onStartClick();
            })

          // Progress + log
          Column() {
            Row({ space: 8 }) {
              Text(this.busy ? '执行进度' : '运行日志')
                .fontSize(14)
                .fontWeight(FontWeight.Medium)
                .fontColor(this.ink)
              Blank()
              Text(this.busy ? `${this.stage} ${this.percent}%` : this.stage)
                .fontSize(11)
                .fontColor(this.busy ? this.cyan : this.muted)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .layoutWeight(1)
                .textAlign(TextAlign.End)
            }
            .width('100%')
            .margin({ bottom: 8 })

            if (this.busy) {
              Progress({ value: this.percent, total: 100, type: ProgressType.Linear })
                .width('100%')
                .height(6)
                .color(this.cyan)
                .backgroundColor('#1B232C')
                .margin({ bottom: 8 })
              Text(this.stage)
                .fontSize(12)
                .fontColor('#B9C4CC')
                .width('100%')
                .margin({ bottom: 8 })
            }
            if (this.resultText.length > 0) {
              Text(this.resultText)
                .fontSize(12)
                .lineHeight(18)
                .fontColor(this.resultOk ? this.okColor : this.danger)
                .width('100%')
                .padding(10)
                .backgroundColor(this.resultOk ? '#10231A' : '#261416')
                .borderRadius(10)
                .border({ width: 1, color: this.resultOk ? '#2D6B4A' : '#5E2A30' })
                .margin({ bottom: 8 })
            }
            if (this.logs.length === 0) {
              Text('暂无日志')
                .fontSize(11)
                .fontColor('#5F6B76')
                .width('100%')
            } else {
              Column({ space: 3 }) {
                ForEach(this.logs.slice(Math.max(0, this.logs.length - 40)), (line: string, idx: number) => {
                  Text(line)
                    .fontSize(10)
                    .lineHeight(15)
                    .fontColor('#9FB0BC')
                    .width('100%')
                    .wordBreak(WordBreak.BREAK_ALL)
                }, (line: string, idx: number) => `${idx}-${line}`)
              }
              .width('100%')
              .padding(10)
              .backgroundColor('#090D11')
              .borderRadius(10)
              .border({ width: 1, color: this.line })
            }
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.panel)
          .borderRadius(14)
          .border({ width: 1, color: this.line })

          Text('镜像校验同 Windows v2.0.5：SHA-256 · GPT 主/备份头 CRC32 · 分区表 CRC32 · p1 EF00 · alternateLBA。\nUSB 写入基于 usbManager Bulk-Only Transport（SCSI WRITE(10)/READ(10)），仅列出 BOT 接口设备。')
            .fontSize(10)
            .lineHeight(15)
            .fontColor('#5F6B76')
            .width('100%')
            .margin({ bottom: 18 })
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 2 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bg)
  }
}