interface BriefItem {
  title: string;
  detail: string;
  source: string;
}

interface LogLine {
  seq: number;
  level: string;
  text: string;
}

@Entry
@Component
struct Index {
  private readonly bg: string = '#07090C';
  private readonly panel: string = '#0F151A';
  private readonly panelRaised: string = '#121B20';
  private readonly line: string = '#27313A';
  private readonly ink: string = '#F3F1E9';
  private readonly muted: string = '#8B979F';
  private readonly faint: string = '#5D6D75';
  private readonly cyan: string = '#8FD8D2';
  private readonly amber: string = '#D6A24A';
  private readonly green: string = '#7FC8A9';

  @State private now: string = '09:41';
  @State private paused: boolean = false;
  @State private reducedMotion: boolean = false;
  @State private stale: boolean = false;
  @State private followTail: boolean = true;
  @State private page: number = 0;
  @State private briefRevision: number = 1;
  @State private briefUpdated: string = '09:41:02';
  @State private revision: number = 12;
  @State private logUpdated: string = '09:41:02';
  @State private logSeq: number = 3;
  @State private pending: number = 0;
  @State private wide: boolean = false;
  @State private logs: LogLine[] = [];
  @State private visibleLogs: LogLine[] = [];
  @State private briefs: BriefItem[] = [
    {
      title: '7A2000 显示链路：LG110 probe 已进入等待态',
      detail: '当前阻塞：混合负载下 GPU fault 计数未归零；先在 1080p 单屏下复测。',
      source: '监观'
    },
    {
      title: '灵台任务 #A17：验收报告正在生成',
      detail: '步骤 3/5：汇总 gsgpu 哈希与串口日志；预计 4 分钟内完成。',
      source: '灵台'
    },
    {
      title: '通政司：2 条新奏报待分流',
      detail: '一条来自知止审批，一条来自太仓配额；默认不打断当前任务。',
      source: '通政'
    }
  ];

  private clockTimer: number = -1;
  private pageTimer: number = -1;
  private logTimer: number = -1;

  aboutToAppear(): void {
    this.logs = this.initialLogs();
    this.visibleLogs = this.logs.slice(-3);
    this.now = this.stamp();
    this.briefUpdated = this.stamp();
    this.logUpdated = this.stamp();

    this.clockTimer = setInterval(() => {
      this.now = this.stamp();
    }, 1000);

    this.pageTimer = setInterval(() => {
      this.advanceBrief();
    }, 6000);

    this.logTimer = setInterval(() => {
      this.appendLog();
    }, 2200);
  }

  aboutToDisappear(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    if (this.pageTimer >= 0) {
      clearInterval(this.pageTimer);
      this.pageTimer = -1;
    }
    if (this.logTimer >= 0) {
      clearInterval(this.logTimer);
      this.logTimer = -1;
    }
  }

  private initialLogs(): LogLine[] {
    return [
      { seq: 1, level: 'INFO', text: 'lingtai: task #A17 accepted' },
      { seq: 2, level: 'INFO', text: 'drm: waiting for gsgpu probe' },
      { seq: 3, level: 'OK', text: 'ledger: revision 12 persisted' }
    ];
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }

  private stamp(): string {
    const date = new Date();
    return `${this.two(date.getHours())}:${this.two(date.getMinutes())}:${this.two(date.getSeconds())}`;
  }

  private freshnessLabel(): string {
    if (this.stale) {
      return 'STALE';
    }
    if (this.paused) {
      return 'PAUSED';
    }
    return 'LIVE';
  }

  private freshnessColor(): string {
    if (this.stale) {
      return this.amber;
    }
    if (this.paused) {
      return this.muted;
    }
    return this.green;
  }

  private advanceBrief(): void {
    if (this.paused || this.reducedMotion || this.stale) {
      return;
    }
    this.page = (this.page + 1) % this.briefs.length;
    this.briefRevision += 1;
    this.briefUpdated = this.stamp();
  }

  private appendLog(): void {
    if (this.paused || this.reducedMotion || this.stale) {
      return;
    }
    const messages: string[] = [
      'ttm: eviction pass 12ms',
      'ipc: reply 0 (9ms)',
      'lingtai: step progress +1',
      'drm: fence wait 4ms',
      'ledger: revision persisted'
    ];
    this.logSeq += 1;
    const index: number = this.logSeq % messages.length;
    const level: string = index === 3 ? 'WARN' : (index === 0 ? 'INFO' : 'OK');
    const next: LogLine = {
      seq: this.logSeq,
      level: level,
      text: messages[index]
    };
    this.logs = this.logs.concat([next]).slice(-40);
    this.revision += 1;
    this.logUpdated = this.stamp();

    if (this.followTail) {
      this.visibleLogs = this.logs.slice(-3);
    } else {
      this.pending += 1;
    }
  }

  private toggleFollow(): void {
    if (this.followTail) {
      this.followTail = false;
      this.pending = 0;
    } else {
      this.followTail = true;
      this.visibleLogs = this.logs.slice(-3);
      this.pending = 0;
    }
  }

  private resetDemo(): void {
    this.paused = false;
    this.reducedMotion = false;
    this.stale = false;
    this.followTail = true;
    this.page = 0;
    this.briefRevision = 1;
    this.revision = 12;
    this.logSeq = 3;
    this.pending = 0;
    this.logs = this.initialLogs();
    this.visibleLogs = this.logs.slice(-3);
    this.briefUpdated = this.stamp();
    this.logUpdated = this.stamp();
  }

  @Builder
  Header() {
    Column({ space: 6 }) {
      Row({ space: 8 }) {
        Text('信息磁贴')
          .fontSize(11)
          .fontColor(this.cyan)
          .fontFamily('monospace')
        Text('契约原型')
          .fontSize(11)
          .fontColor(this.faint)
          .fontFamily('monospace')
        Text(this.freshnessLabel())
          .fontSize(10)
          .fontColor(this.freshnessColor())
          .fontFamily('monospace')
      }
      .width('100%')

      Text('2×1 奏报流 / 2×2 任务日志')
        .fontSize(25)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')

      Text('只验证交互：分页、暂停、减少动态、断流 stale、日志上翻不抢滚动。')
        .fontSize(12)
        .fontColor(this.muted)
        .lineHeight(19)
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  BriefTile() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 6 }) {
          Text('●')
            .fontSize(9)
            .fontColor(this.freshnessColor())
          Text('通政司 · 常驻奏报')
            .fontSize(11)
            .fontColor(this.freshnessColor())
        }
        Text(`${this.page + 1}/${this.briefs.length}`)
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Text(this.briefs[this.page].title)
        .fontSize(19)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .lineHeight(27)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(this.briefs[this.page].detail)
        .fontSize(12)
        .fontColor(this.muted)
        .lineHeight(19)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Divider()
        .color(this.line)
        .margin({ top: 2, bottom: 2 })

      Row() {
        Text(`${this.briefs[this.page].source} · ${this.briefUpdated}`)
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
        Text(this.freshnessLabel())
          .fontSize(10)
          .fontColor(this.freshnessColor())
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)
    }
    .width('100%')
    .height(184)
    .padding(16)
    .backgroundColor(this.panel)
    .borderRadius(18)
    .border({ width: 1, color: this.line })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  LogTile() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 6 }) {
          Text('●')
            .fontSize(9)
            .fontColor(this.freshnessColor())
          Text('灵台 · 任务日志')
            .fontSize(11)
            .fontColor(this.freshnessColor())
        }
        Text(`rev ${this.revision}`)
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Text('任务 #A17 · 生成验收报告')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')

      Row() {
        Text('进度 62%')
          .fontSize(11)
          .fontColor(this.cyan)
        Text('步骤 3/5 · 日志尾部跟随')
          .fontSize(11)
          .fontColor(this.faint)
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Stack({ alignContent: Alignment.Start }) {
        Row()
          .width('100%')
          .height(4)
          .backgroundColor('#243039')
          .borderRadius(2)
        Row()
          .width('62%')
          .height(4)
          .backgroundColor(this.cyan)
          .borderRadius(2)
      }
      .width('100%')
      .height(4)

      Divider()
        .color(this.line)
        .margin({ top: 2, bottom: 2 })

      Column({ space: 5 }) {
        ForEach(this.visibleLogs, (item: LogLine) => {
          Row({ space: 7 }) {
            Text(`#${item.seq}`)
              .fontSize(10)
              .fontColor(this.faint)
              .fontFamily('monospace')
              .width(28)
            Text(item.level)
              .fontSize(10)
              .fontColor(item.level === 'WARN' ? this.amber : this.cyan)
              .fontFamily('monospace')
              .width(36)
            Text(item.text)
              .fontSize(11)
              .fontColor(this.ink)
              .fontFamily('monospace')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1)
          }
          .width('100%')
        }, (item: LogLine) => item.seq.toString())
      }
      .width('100%')
      .height(78)
      .alignItems(HorizontalAlign.Start)

      Blank()

      Row() {
        Text(`账本 rev ${this.revision} · ${this.logUpdated}`)
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
        if (this.pending > 0) {
          Text(`${this.pending} 条新日志`)
            .fontSize(10)
            .fontColor(this.amber)
            .fontFamily('monospace')
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row({ space: 8 }) {
        Button(this.followTail ? '模拟上翻 · 暂停跟随' : '回到最新')
          .height(32)
          .fontSize(11)
          .fontColor(this.ink)
          .backgroundColor('#1A252B')
          .borderRadius(8)
          .onClick(() => {
            this.toggleFollow();
          })
        Text(this.followTail ? '跟随中' : '已冻结视图')
          .fontSize(10)
          .fontColor(this.followTail ? this.green : this.amber)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.Start)
    }
    .width('100%')
    .height(340)
    .padding(16)
    .backgroundColor(this.panelRaised)
    .borderRadius(18)
    .border({ width: 1, color: this.line })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  ControlRow(title: string, desc: string, isOn: boolean) {
    Row({ space: 10 }) {
      Column({ space: 3 }) {
        Text(title)
          .fontSize(13)
          .fontColor(this.ink)
        Text(desc)
          .fontSize(10)
          .fontColor(this.faint)
          .lineHeight(15)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .onChange((value: boolean) => {
          if (title === '暂停刷新') {
            this.paused = value;
          } else if (title === '减少动态效果') {
            this.reducedMotion = value;
          } else if (title === '强制断流') {
            this.stale = value;
            if (!value) {
              this.briefUpdated = this.stamp();
              this.logUpdated = this.stamp();
            }
          }
        })
    }
    .width('100%')
    .padding({ top: 9, bottom: 9 })
  }

  @Builder
  Controls() {
    Column({ space: 2 }) {
      Text('交互开关')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')
        .margin({ bottom: 2 })

      this.ControlRow('暂停刷新', '停掉分页与日志追加，显示 PAUSED', this.paused)
      Divider().color(this.line)
      this.ControlRow('减少动态效果', '冻结分页与日志，改为静态显示', this.reducedMotion)
      Divider().color(this.line)
      this.ControlRow('强制断流', '保留上次快照，显示 STALE 与旧时间', this.stale)

      Row({ space: 10 }) {
        Button('重置演示')
          .height(34)
          .fontSize(11)
          .fontColor(this.ink)
          .backgroundColor('#1A252B')
          .borderRadius(8)
          .onClick(() => {
            this.resetDemo();
          })
        Text('3A6000 预算：同时活跃滚动磁贴 ≤2')
          .fontSize(10)
          .fontColor(this.faint)
          .layoutWeight(1)
      }
      .width('100%')
      .margin({ top: 10 })
    }
    .width('100%')
    .padding(16)
    .backgroundColor(this.panel)
    .borderRadius(18)
    .border({ width: 1, color: this.line })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack() {
      Scroll() {
        Row() {
          Column({ space: 18 }) {
            this.Header()

            if (this.wide) {
              Row({ space: 18 }) {
                Column({ space: 18 }) {
                  this.BriefTile()
                  this.LogTile()
                }
                .layoutWeight(2)
                .alignItems(HorizontalAlign.Start)

                Column({ space: 18 }) {
                  this.Controls()
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
              }
              .width('100%')
              .alignItems(VerticalAlign.Top)
            } else {
              this.BriefTile()
              this.LogTile()
              this.Controls()
            }

            Text(`Shuyuan AgentOS · information tile prototype · ${this.now}`)
              .fontSize(10)
              .fontColor(this.faint)
              .fontFamily('monospace')
              .width('100%')
          }
          .width('100%')
          .constraintSize({ maxWidth: 1360 })
          .padding({ left: 20, right: 20, top: 56, bottom: 44 })
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bg)
    .onAreaChange((_oldValue: Area, newValue: Area) => {
      const width = parseFloat(newValue.width.toString());
      this.wide = width >= 760;
    })
  }
}
