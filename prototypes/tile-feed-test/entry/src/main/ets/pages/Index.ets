import { MockTileFeed, TileDelta, TileSnapshot } from '../feed/TileFeed';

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
  @State private briefUpdated: string = '--:--:--';
  @State private briefTitle: string = '7A2000 显示链路：LG110 probe 已进入等待态';
  @State private briefDetail: string = '当前阻塞：混合负载下 GPU fault 计数未归零；先在 1080p 单屏下复测。';
  @State private briefSource: string = '监观';
  @State private briefPages: number = 3;
  @State private revision: number = 12;
  @State private logUpdated: string = '--:--:--';
  @State private taskTitle: string = '任务 #A17 · 生成验收报告';
  @State private taskProgress: number = 62;
  @State private taskStep: string = '3 / 5';
  @State private pending: number = 0;
  @State private wide: boolean = false;
  @State private skySnap: TileSnapshot = {
    tileId: 'sky',
    revision: 0,
    updatedAt: 0,
    lastSuccessAt: 0,
    freshness: 'live',
    source: '监观',
    payload: {
      time: '--:--:--',
      network: '有线 · 1G',
      cpu: '18%',
      memory: '5.2 / 16 GB'
    }
  };
  @State private abilitySnap: TileSnapshot = {
    tileId: 'ability',
    revision: 0,
    updatedAt: 0,
    lastSuccessAt: 0,
    freshness: 'live',
    source: '灵枢',
    payload: {
      title: '问天',
      subtitle: '全局搜索 / 意图入口',
      action: 'Super'
    }
  };
  @State private logs: LogLine[] = [];
  @State private visibleLogs: LogLine[] = [];

  private clockTimer: number = -1;
  private feed: MockTileFeed = new MockTileFeed();
  private unsubBrief: () => void = () => {};
  private unsubTask: () => void = () => {};
  private unsubSky: () => void = () => {};

  aboutToAppear(): void {
    this.logs = this.initialLogs();
    this.visibleLogs = this.logs.slice(-3);
    this.now = this.stamp();

    this.clockTimer = setInterval(() => {
      this.now = this.stamp();
    }, 1000);

    this.connectFeed();
  }

  aboutToDisappear(): void {
    if (this.clockTimer >= 0) {
      clearInterval(this.clockTimer);
      this.clockTimer = -1;
    }
    this.unsubBrief();
    this.unsubTask();
    this.unsubSky();
    this.feed.dispose();
  }

  private connectFeed(): void {
    this.feed.start();
    this.feed.getSnapshot('brief').then((snapshot: TileSnapshot) => {
      this.applyBriefSnapshot(snapshot);
      this.feed.setPriority('brief', 'visible');
      this.unsubBrief = this.feed.subscribe('brief', (delta: TileDelta) => {
        this.applyBriefDelta(delta);
      });
    }).catch(() => {
    });

    this.feed.getSnapshot('task').then((snapshot: TileSnapshot) => {
      this.applyTaskSnapshot(snapshot);
      this.feed.setPriority('task', 'visible');
      this.unsubTask = this.feed.subscribe('task', (delta: TileDelta) => {
        this.applyTaskDelta(delta);
      });
    }).catch(() => {
    });

    this.feed.getSnapshot('sky').then((snapshot: TileSnapshot) => {
      this.skySnap = snapshot;
      this.feed.setPriority('sky', 'visible');
      this.unsubSky = this.feed.subscribe('sky', (delta: TileDelta) => {
        this.applySkyDelta(delta);
      });
    }).catch(() => {
    });

    this.feed.getSnapshot('ability').then((snapshot: TileSnapshot) => {
      this.abilitySnap = snapshot;
    }).catch(() => {
    });
  }

  private applyBriefSnapshot(snapshot: TileSnapshot): void {
    this.briefRevision = snapshot.revision;
    this.briefUpdated = this.formatMs(snapshot.updatedAt);
    this.briefPages = snapshot.payload.pages !== undefined ? snapshot.payload.pages : 3;
    this.page = (snapshot.payload.page !== undefined ? snapshot.payload.page : 1) - 1;
    if (this.page < 0) {
      this.page = 0;
    }
    if (snapshot.payload.title !== undefined) {
      this.briefTitle = snapshot.payload.title;
    }
    if (snapshot.payload.detail !== undefined) {
      this.briefDetail = snapshot.payload.detail;
    }
    if (snapshot.payload.source !== undefined) {
      this.briefSource = snapshot.payload.source;
    }
  }

  private applyBriefDelta(delta: TileDelta): void {
    if (this.paused || this.reducedMotion || this.stale) {
      return;
    }
    const patch = delta.patch;
    this.briefRevision = delta.revision;
    this.briefUpdated = this.formatMs(delta.updatedAt);
    if (patch.title !== undefined) {
      this.briefTitle = patch.title;
    }
    if (patch.detail !== undefined) {
      this.briefDetail = patch.detail;
    }
    if (patch.source !== undefined) {
      this.briefSource = patch.source;
    }
    if (patch.pages !== undefined) {
      this.briefPages = patch.pages;
    }
    if (patch.page !== undefined) {
      this.page = patch.page - 1;
      if (this.page < 0) {
        this.page = 0;
      }
    }
  }

  private applyTaskSnapshot(snapshot: TileSnapshot): void {
    this.revision = snapshot.revision;
    this.logUpdated = this.formatMs(snapshot.updatedAt);
    this.taskTitle = snapshot.payload.title !== undefined ? snapshot.payload.title : this.taskTitle;
    this.taskProgress = snapshot.payload.progress !== undefined ? snapshot.payload.progress : this.taskProgress;
    this.taskStep = snapshot.payload.step !== undefined ? snapshot.payload.step : this.taskStep;
    this.logs = snapshot.payload.logs !== undefined ? snapshot.payload.logs : [];
    this.visibleLogs = this.logs.slice(-3);
  }

  private applyTaskDelta(delta: TileDelta): void {
    if (this.paused || this.reducedMotion || this.stale) {
      return;
    }
    const patch = delta.patch;
    this.revision = delta.revision;
    this.logUpdated = this.formatMs(delta.updatedAt);
    if (patch.title !== undefined) {
      this.taskTitle = patch.title;
    }
    if (patch.progress !== undefined) {
      this.taskProgress = patch.progress;
    }
    if (patch.step !== undefined) {
      this.taskStep = patch.step;
    }
    if (patch.logs !== undefined) {
      this.logs = patch.logs;
      if (this.followTail) {
        this.visibleLogs = this.logs.slice(-3);
      } else {
        this.pending += 1;
      }
    }
  }

  private applySkyDelta(delta: TileDelta): void {
    if (this.paused || this.reducedMotion || this.stale) {
      return;
    }
    const current = this.skySnap.payload;
    this.skySnap = {
      tileId: 'sky',
      revision: delta.revision,
      updatedAt: delta.updatedAt,
      lastSuccessAt: delta.updatedAt,
      freshness: 'live',
      source: this.skySnap.source,
      payload: {
        time: delta.patch.time !== undefined ? delta.patch.time : current.time,
        network: delta.patch.network !== undefined ? delta.patch.network : current.network,
        cpu: delta.patch.cpu !== undefined ? delta.patch.cpu : current.cpu,
        memory: delta.patch.memory !== undefined ? delta.patch.memory : current.memory
      }
    };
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

  private formatMs(ms: number): string {
    if (ms <= 0) {
      return '--:--:--';
    }
    const date = new Date(ms);
    return `${this.two(date.getHours())}:${this.two(date.getMinutes())}:${this.two(date.getSeconds())}`;
  }

  private value(input: string | undefined, fallback: string): string {
    return input !== undefined ? input : fallback;
  }

  private freshnessLabel(): string {
    if (this.stale) {
      return 'STALE';
    }
    if (this.paused || this.reducedMotion) {
      return 'PAUSED';
    }
    return 'LIVE';
  }

  private freshnessColor(): string {
    if (this.stale) {
      return this.amber;
    }
    if (this.paused || this.reducedMotion) {
      return this.muted;
    }
    return this.green;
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
    this.pending = 0;
    this.logs = this.initialLogs();
    this.visibleLogs = this.logs.slice(-3);
    this.briefUpdated = '--:--:--';
    this.logUpdated = '--:--:--';
    this.feed.reset();
    this.feed.start();
    this.feed.getSnapshot('brief').then((snapshot: TileSnapshot) => {
      this.applyBriefSnapshot(snapshot);
    }).catch(() => {
    });
    this.feed.getSnapshot('task').then((snapshot: TileSnapshot) => {
      this.applyTaskSnapshot(snapshot);
    }).catch(() => {
    });
    this.feed.getSnapshot('sky').then((snapshot: TileSnapshot) => {
      this.skySnap = snapshot;
    }).catch(() => {
    });
    this.feed.getSnapshot('ability').then((snapshot: TileSnapshot) => {
      this.abilitySnap = snapshot;
    }).catch(() => {
    });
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
        Text('TileFeed mock')
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
        Text(this.freshnessLabel())
          .fontSize(10)
          .fontColor(this.freshnessColor())
          .fontFamily('monospace')
      }
      .width('100%')

      Text('2×1 奏报 / 天象 / 能力 · 2×2 任务日志')
        .fontSize(24)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .maxLines(2)
        .width('100%')

      Text('四类磁贴同屏：奏报、天象、能力、任务日志；滚动磁贴预算 2/2。')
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
        Text(`${this.page + 1}/${this.briefPages}`)
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Text(this.briefTitle)
        .fontSize(19)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .lineHeight(27)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Text(this.briefDetail)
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
        Text(`${this.briefSource} · ${this.briefUpdated}`)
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
        Row({ space: 8 }) {
          Text(`rev ${this.revision}`)
            .fontSize(10)
            .fontColor(this.faint)
            .fontFamily('monospace')
          Text(this.freshnessLabel())
            .fontSize(10)
            .fontColor(this.freshnessColor())
            .fontFamily('monospace')
        }
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Text(this.taskTitle)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')

      Row() {
        Text(`进度 ${this.taskProgress}%`)
          .fontSize(11)
          .fontColor(this.cyan)
        Text(`步骤 ${this.taskStep} · ${this.followTail ? '日志尾部跟随' : '视图已冻结'}`)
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
          .width(`${this.taskProgress}%`)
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
  SkyTile() {
    Column({ space: 8 }) {
      Row() {
        Row({ space: 6 }) {
          Text('●')
            .fontSize(9)
            .fontColor(this.freshnessColor())
          Text('天象 · 太仓/网络')
            .fontSize(11)
            .fontColor(this.cyan)
        }
        Text('LOW 5s')
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Row() {
        Text(this.value(this.skySnap.payload.time, '--:--:--'))
          .fontSize(26)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.ink)
          .fontFamily('monospace')
        Text(this.value(this.skySnap.payload.network, '有线 · 1G'))
          .fontSize(10)
          .fontColor(this.muted)
          .layoutWeight(1)
          .textAlign(TextAlign.End)
      }
      .width('100%')
      .alignItems(VerticalAlign.Bottom)

      Row({ space: 18 }) {
        this.Metric('CPU', this.value(this.skySnap.payload.cpu, '--'))
        this.Metric('内存', this.value(this.skySnap.payload.memory, '--'))
        this.Metric('刷新', '5s')
      }
      .width('100%')

      Blank()

      Row() {
        Text(`${this.skySnap.source} · ${this.formatMs(this.skySnap.updatedAt)}`)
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
  Metric(label: string, value: string) {
    Column({ space: 2 }) {
      Text(label)
        .fontSize(9)
        .fontColor(this.faint)
        .fontFamily('monospace')
      Text(value)
        .fontSize(13)
        .fontColor(this.ink)
        .fontFamily('monospace')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  @Builder
  AbilityTile() {
    Column({ space: 10 }) {
      Row() {
        Row({ space: 6 }) {
          Text('●')
            .fontSize(9)
            .fontColor(this.cyan)
          Text('能力 · 固定入口')
            .fontSize(11)
            .fontColor(this.cyan)
        }
        Text('STATIC')
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Text(this.value(this.abilitySnap.payload.title, '问天'))
        .fontSize(22)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')

      Text(this.value(this.abilitySnap.payload.subtitle, '全局搜索 / 意图入口'))
        .fontSize(11)
        .fontColor(this.muted)
        .lineHeight(17)
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')

      Blank()

      Row({ space: 8 }) {
        Text(this.value(this.abilitySnap.payload.action, 'Super'))
          .fontSize(10)
          .fontColor(this.ink)
          .fontFamily('monospace')
          .padding({ left: 8, right: 8, top: 4, bottom: 4 })
          .backgroundColor('#1A252B')
          .borderRadius(6)
          .border({ width: 1, color: this.line })
        Text('灵枢 · 不滚动')
          .fontSize(10)
          .fontColor(this.faint)
          .fontFamily('monospace')
      }
      .width('100%')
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
  Controls() {
    Column({ space: 2 }) {
      Text('交互开关')
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .width('100%')
        .margin({ bottom: 2 })

      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('暂停刷新')
            .fontSize(13)
            .fontColor(this.ink)
          Text('停掉分页与日志追加，显示 PAUSED')
            .fontSize(10)
            .fontColor(this.faint)
            .lineHeight(15)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: $$this.paused })
          .onChange((value: boolean) => {
            this.paused = value;
          })
      }
      .width('100%')
      .padding({ top: 9, bottom: 9 })

      Divider().color(this.line)

      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('减少动态效果')
            .fontSize(13)
            .fontColor(this.ink)
          Text('冻结分页、日志与天象，改为静态显示')
            .fontSize(10)
            .fontColor(this.faint)
            .lineHeight(15)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: $$this.reducedMotion })
          .onChange((value: boolean) => {
            this.reducedMotion = value;
          })
      }
      .width('100%')
      .padding({ top: 9, bottom: 9 })

      Divider().color(this.line)

      Row({ space: 10 }) {
        Column({ space: 3 }) {
          Text('强制断流')
            .fontSize(13)
            .fontColor(this.ink)
          Text('保留上次快照，显示 STALE 与旧时间')
            .fontSize(10)
            .fontColor(this.faint)
            .lineHeight(15)
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        Toggle({ type: ToggleType.Switch, isOn: $$this.stale })
          .onChange((value: boolean) => {
            this.stale = value;
          })
      }
      .width('100%')
      .padding({ top: 9, bottom: 9 })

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
        Column({ space: 3 }) {
          Row({ space: 4 }) {
            Text('滚动磁贴')
              .fontSize(10)
              .fontColor(this.faint)
            Text('2 / 2')
              .fontSize(10)
              .fontColor(this.cyan)
              .fontFamily('monospace')
            Text('预算')
              .fontSize(10)
              .fontColor(this.faint)
          }
          Text('天象 5s 低频 · 能力静态')
            .fontSize(10)
            .fontColor(this.faint)
        }
        .alignItems(HorizontalAlign.Start)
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
                  Row({ space: 18 }) {
                    Column() {
                      this.SkyTile()
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)

                    Column() {
                      this.AbilityTile()
                    }
                    .layoutWeight(1)
                    .alignItems(HorizontalAlign.Start)
                  }
                  .width('100%')
                  .alignItems(VerticalAlign.Top)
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
              this.SkyTile()
              this.AbilityTile()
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
