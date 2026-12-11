/**
 * TileFeed 契约的本地 mock 实现。
 *
 * 只服务于 ArkUI 原型：一个统一 tick 多路复用四个磁贴的订阅，
 * 不按磁贴各起定时器；真实实现应替换为通政/监观/任务账本适配层。
 */

export type TileFreshness = 'live' | 'stale' | 'paused' | 'error';

export type TilePriority = 'visible' | 'background';

export interface FeedLogLine {
  seq: number;
  level: string;
  text: string;
}

export interface TilePayload {
  title?: string;
  detail?: string;
  source?: string;
  page?: number;
  pages?: number;
  progress?: number;
  step?: string;
  logs?: FeedLogLine[];
  time?: string;
  network?: string;
  cpu?: string;
  memory?: string;
  subtitle?: string;
  action?: string;
}

export interface TileDelta {
  tileId: string;
  revision: number;
  updatedAt: number;
  patch: TilePayload;
}

export interface TileSnapshot {
  tileId: string;
  revision: number;
  updatedAt: number;
  lastSuccessAt: number;
  freshness: TileFreshness;
  source: string;
  payload: TilePayload;
}

export interface TileFeed {
  getSnapshot(tileId: string): Promise<TileSnapshot>;
  subscribe(tileId: string, onDelta: (delta: TileDelta) => void): () => void;
  setPriority(tileId: string, priority: TilePriority): void;
  pause(tileId: string): void;
  resume(tileId: string): Promise<TileSnapshot>;
  ack(tileId: string, revision: number): void;
}

interface BriefItem {
  title: string;
  detail: string;
  source: string;
}

export class MockTileFeed implements TileFeed {
  private snapshots: Map<string, TileSnapshot> = new Map();
  private listeners: Map<string, ((delta: TileDelta) => void)[]> = new Map();
  private priorities: Map<string, TilePriority> = new Map();
  private pausedTiles: Map<string, boolean> = new Map();
  private nextDue: Map<string, number> = new Map();
  private acked: Map<string, number> = new Map();
  private timerId: number = -1;

  private briefPage: number = 1;
  private briefFinished: boolean = false;
  private taskSeq: number = 3;
  private taskRevision: number = 12;
  private tick: number = 0;

  private readonly briefPages: number = 3;
  private readonly briefItems: BriefItem[] = [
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

  constructor() {
    this.seed();
    this.start();
  }

  getSnapshot(tileId: string): Promise<TileSnapshot> {
    const snapshot = this.snapshots.get(tileId);
    if (snapshot === undefined) {
      return Promise.reject(new Error(`unknown tile: ${tileId}`));
    }
    return Promise.resolve(this.copySnapshot(snapshot));
  }

  subscribe(tileId: string, onDelta: (delta: TileDelta) => void): () => void {
    const list = this.listeners.get(tileId);
    if (list === undefined) {
      this.listeners.set(tileId, [onDelta]);
    } else {
      list.push(onDelta);
    }
    if (!this.nextDue.has(tileId)) {
      const lead: number = tileId === 'brief' ? 6000 : (tileId === 'task' ? 2200 : 0);
      this.nextDue.set(tileId, Date.now() + lead);
    }
    return () => {
      const current = this.listeners.get(tileId);
      if (current === undefined) {
        return;
      }
      const index = current.indexOf(onDelta);
      if (index >= 0) {
        current.splice(index, 1);
      }
    };
  }

  setPriority(tileId: string, priority: TilePriority): void {
    this.priorities.set(tileId, priority);
    if (priority === 'visible' && !this.isPaused(tileId)) {
      this.nextDue.set(tileId, Date.now());
    }
  }

  pause(tileId: string): void {
    this.pausedTiles.set(tileId, true);
    const snapshot = this.snapshots.get(tileId);
    if (snapshot !== undefined) {
      this.snapshots.set(tileId, {
        tileId: snapshot.tileId,
        revision: snapshot.revision,
        updatedAt: snapshot.updatedAt,
        lastSuccessAt: snapshot.lastSuccessAt,
        freshness: 'paused',
        source: snapshot.source,
        payload: snapshot.payload
      });
    }
  }

  resume(tileId: string): Promise<TileSnapshot> {
    this.pausedTiles.set(tileId, false);
    const snapshot = this.snapshots.get(tileId);
    if (snapshot === undefined) {
      return Promise.reject(new Error(`unknown tile: ${tileId}`));
    }
    const resumed: TileSnapshot = {
      tileId: snapshot.tileId,
      revision: snapshot.revision,
      updatedAt: snapshot.updatedAt,
      lastSuccessAt: snapshot.lastSuccessAt,
      freshness: 'live',
      source: snapshot.source,
      payload: snapshot.payload
    };
    this.snapshots.set(tileId, resumed);
    this.nextDue.set(tileId, Date.now());
    return Promise.resolve(this.copySnapshot(resumed));
  }

  ack(tileId: string, revision: number): void {
    this.acked.set(tileId, revision);
  }

  reset(): void {
    this.briefPage = 1;
    this.briefFinished = false;
    this.taskSeq = 3;
    this.taskRevision = 12;
    this.tick = 0;
    this.seed();
    this.nextDue.clear();
    const now = Date.now();
    this.nextDue.set('brief', now + 6000);
    this.nextDue.set('task', now + 2200);
    this.nextDue.set('sky', now);
  }

  dispose(): void {
    if (this.timerId >= 0) {
      clearInterval(this.timerId);
      this.timerId = -1;
    }
    this.listeners.clear();
  }

  private seed(): void {
    const now = Date.now();
    this.snapshots.set('brief', {
      tileId: 'brief',
      revision: 1,
      updatedAt: now,
      lastSuccessAt: now,
      freshness: 'live',
      source: '通政',
      payload: {
        title: this.briefItems[0].title,
        detail: this.briefItems[0].detail,
        source: this.briefItems[0].source,
        page: 1,
        pages: this.briefPages
      }
    });
    this.snapshots.set('task', {
      tileId: 'task',
      revision: this.taskRevision,
      updatedAt: now,
      lastSuccessAt: now,
      freshness: 'live',
      source: '灵台',
      payload: {
        title: '任务 #A17 · 生成验收报告',
        progress: 62,
        step: '3 / 5',
        logs: [
          { seq: 1, level: 'INFO', text: 'lingtai: task #A17 accepted' },
          { seq: 2, level: 'INFO', text: 'drm: waiting for gsgpu probe' },
          { seq: 3, level: 'OK', text: 'ledger: revision 12 persisted' }
        ]
      }
    });
    this.snapshots.set('sky', {
      tileId: 'sky',
      revision: 1,
      updatedAt: now,
      lastSuccessAt: now,
      freshness: 'live',
      source: '监观',
      payload: {
        time: this.stamp(now),
        network: '有线 · 1G',
        cpu: '18%',
        memory: '5.2 / 16 GB'
      }
    });
    this.snapshots.set('ability', {
      tileId: 'ability',
      revision: 1,
      updatedAt: now,
      lastSuccessAt: now,
      freshness: 'live',
      source: '灵枢',
      payload: {
        title: '问天',
        subtitle: '全局搜索 / 意图入口',
        action: 'Super'
      }
    });
  }

  start(): void {
    if (this.timerId >= 0) {
      return;
    }
    this.timerId = setInterval(() => {
      this.onTick();
    }, 500);
  }

  private onTick(): void {
    const now = Date.now();
    this.tick += 1;
    this.maybeBrief(now);
    this.maybeTask(now);
    this.maybeSky(now);
  }

  private maybeBrief(now: number): void {
    if (this.briefFinished || !this.isActive('brief', now)) {
      return;
    }
    this.briefPage += 1;
    if (this.briefPage > this.briefPages) {
      this.briefPage = this.briefPages;
      this.briefFinished = true;
      return;
    }
    const item = this.briefItems[this.briefPage - 1];
    const revision = this.nextRevision('brief');
    this.emit('brief', revision, now, {
      title: item.title,
      detail: item.detail,
      source: item.source,
      page: this.briefPage,
      pages: this.briefPages
    });
    this.nextDue.set('brief', now + 6000);
  }

  private maybeTask(now: number): void {
    if (!this.isActive('task', now)) {
      return;
    }
    this.taskSeq += 1;
    this.taskRevision += 1;
    const messages: string[] = [
      'ttm: eviction pass 12ms',
      'ipc: reply 0 (9ms)',
      'lingtai: step progress +1',
      'drm: fence wait 4ms',
      'ledger: revision persisted'
    ];
    const index: number = this.taskSeq % messages.length;
    const level: string = index === 3 ? 'WARN' : (index === 0 ? 'INFO' : 'OK');
    const logs = this.currentTaskLogs();
    logs.push({ seq: this.taskSeq, level: level, text: messages[index] });
    const trimmed = logs.slice(-40);
    this.emit('task', this.taskRevision, now, {
      logs: trimmed,
      progress: 62,
      step: '3 / 5'
    });
    this.nextDue.set('task', now + 2200);
  }

  private maybeSky(now: number): void {
    if (!this.isActive('sky', now)) {
      return;
    }
    const revision = this.nextRevision('sky');
    const cpu: number = 18 + (this.tick % 7);
    const memory: string = this.tick % 2 === 0 ? '5.2 / 16 GB' : '5.3 / 16 GB';
    this.emit('sky', revision, now, {
      time: this.stamp(now),
      network: '有线 · 1G',
      cpu: `${cpu}%`,
      memory: memory
    });
    this.nextDue.set('sky', now + 5000);
  }

  private currentTaskLogs(): FeedLogLine[] {
    const snapshot = this.snapshots.get('task');
    if (snapshot === undefined || snapshot.payload.logs === undefined) {
      return [];
    }
    return snapshot.payload.logs.slice();
  }

  private isActive(tileId: string, now: number): boolean {
    const subs = this.listeners.get(tileId);
    if (subs === undefined || subs.length === 0) {
      return false;
    }
    if (this.isPaused(tileId) || this.priorities.get(tileId) === 'background') {
      return false;
    }
    const due = this.nextDue.get(tileId);
    if (due === undefined) {
      this.nextDue.set(tileId, now);
      return false;
    }
    return now >= due;
  }

  private isPaused(tileId: string): boolean {
    return this.pausedTiles.get(tileId) === true;
  }

  private nextRevision(tileId: string): number {
    const snapshot = this.snapshots.get(tileId);
    return snapshot === undefined ? 1 : snapshot.revision + 1;
  }

  private emit(tileId: string, revision: number, updatedAt: number, patch: TilePayload): void {
    const snapshot = this.snapshots.get(tileId);
    if (snapshot === undefined) {
      return;
    }
    const next: TileSnapshot = {
      tileId: snapshot.tileId,
      revision: revision,
      updatedAt: updatedAt,
      lastSuccessAt: updatedAt,
      freshness: 'live',
      source: snapshot.source,
      payload: this.mergePayload(snapshot.payload, patch)
    };
    this.snapshots.set(tileId, next);
    const subs = this.listeners.get(tileId);
    if (subs === undefined) {
      return;
    }
    const delta: TileDelta = {
      tileId: tileId,
      revision: revision,
      updatedAt: updatedAt,
      patch: patch
    };
    subs.slice().forEach((listener: (delta: TileDelta) => void) => {
      listener(delta);
    });
  }

  private mergePayload(base: TilePayload, patch: TilePayload): TilePayload {
    return {
      title: patch.title !== undefined ? patch.title : base.title,
      detail: patch.detail !== undefined ? patch.detail : base.detail,
      source: patch.source !== undefined ? patch.source : base.source,
      page: patch.page !== undefined ? patch.page : base.page,
      pages: patch.pages !== undefined ? patch.pages : base.pages,
      progress: patch.progress !== undefined ? patch.progress : base.progress,
      step: patch.step !== undefined ? patch.step : base.step,
      logs: patch.logs !== undefined ? patch.logs : base.logs,
      time: patch.time !== undefined ? patch.time : base.time,
      network: patch.network !== undefined ? patch.network : base.network,
      cpu: patch.cpu !== undefined ? patch.cpu : base.cpu,
      memory: patch.memory !== undefined ? patch.memory : base.memory,
      subtitle: patch.subtitle !== undefined ? patch.subtitle : base.subtitle,
      action: patch.action !== undefined ? patch.action : base.action
    };
  }

  private copySnapshot(snapshot: TileSnapshot): TileSnapshot {
    return {
      tileId: snapshot.tileId,
      revision: snapshot.revision,
      updatedAt: snapshot.updatedAt,
      lastSuccessAt: snapshot.lastSuccessAt,
      freshness: snapshot.freshness,
      source: snapshot.source,
      payload: this.mergePayload(snapshot.payload, {})
    };
  }

  private stamp(ms: number): string {
    const date = new Date(ms);
    return `${this.two(date.getHours())}:${this.two(date.getMinutes())}:${this.two(date.getSeconds())}`;
  }

  private two(value: number): string {
    return value < 10 ? `0${value}` : `${value}`;
  }
}
