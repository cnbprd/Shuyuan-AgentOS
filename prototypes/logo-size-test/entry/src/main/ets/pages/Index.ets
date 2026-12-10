@Entry
@Component
struct Index {
  private readonly bg: string = '#07090C';
  private readonly panel: string = '#0E1318';
  private readonly line: string = '#232B33';
  private readonly ink: string = '#F5F2E9';
  private readonly muted: string = '#8C969F';
  private readonly cyan: string = '#8FD8D2';

  @Builder
  Logo(size: number, a3: boolean) {
    Stack() {
      if (a3) {
        Image($r('app.media.logo_a3'))
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.High)
      } else {
        Image($r('app.media.logo_a'))
          .width(size)
          .height(size)
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.High)
      }
    }
    .width(96)
    .height(96)
    .backgroundColor('#10151A')
    .borderRadius(22)
    .border({ width: 1, color: '#28313A' })
  }

  @Builder
  Cell(label: string, size: number, a3: boolean) {
    Column({ space: 8 }) {
      this.Logo(size, a3)
      Text(label)
        .fontSize(11)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
      Text(`${size} vp`)
        .fontSize(10)
        .fontColor(this.muted)
    }
    .width(96)
    .alignItems(HorizontalAlign.Center)
  }

  @Builder
  Tile(opacity: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      Text('09:41')
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.ink)
        .margin({ left: 10, top: 9 })

      Image($r('app.media.logo_a3'))
        .width(24)
        .height(24)
        .objectFit(ImageFit.Contain)
        .interpolation(ImageInterpolation.High)
        .opacity(opacity)
        .position({ x: 62, y: 62 })
    }
    .width(96)
    .height(96)
    .backgroundColor('#11161C')
    .borderRadius(22)
    .border({ width: 1, color: '#28313A' })
  }

  @Builder
  SectionTitle(index: string, title: string, note: string) {
    Column({ space: 4 }) {
      Row({ space: 10 }) {
        Text(index)
          .fontSize(11)
          .fontColor(this.cyan)
          .fontFamily('monospace')
        Text(title)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.ink)
      }
      .width('100%')

      Text(note)
        .fontSize(11)
        .fontColor(this.muted)
        .lineHeight(17)
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Stack() {
      Scroll() {
        Column({ space: 28 }) {
          Column({ space: 10 }) {
            Text('枢元 · 主标像素验收')
              .fontSize(25)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.ink)
              .width('100%')

            Text('A3 128 / A 140 · 全屏深底 · 16 / 24 / 32 vp')
              .fontSize(12)
              .fontColor(this.cyan)
              .width('100%')

            Text('看三件事：16 vp 的 S 缝是否糊死；24 vp 是否仍锐利；24 vp 放进磁贴后是否抢时间文字。')
              .fontSize(12)
              .fontColor(this.muted)
              .lineHeight(19)
              .width('100%')
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Divider().color(this.line)

          Column({ space: 14 }) {
            this.SectionTitle('01', 'A3 · 128 线宽', '主推候选；96 vp 验收格内按 16 / 24 / 32 vp 实际渲染。')
            Row({ space: 12 }) {
              this.Cell('A3', 16, true)
              this.Cell('A3', 24, true)
              this.Cell('A3', 32, true)
            }
            .width('100%')
            .justifyContent(FlexAlign.Start)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 14 }) {
            this.SectionTitle('02', 'A · 140 线宽', '小尺寸光学加粗备选；与 A3 同格对比，不单独成为第二品牌。')
            Row({ space: 12 }) {
              this.Cell('A', 16, false)
              this.Cell('A', 24, false)
              this.Cell('A', 32, false)
            }
            .width('100%')
            .justifyContent(FlexAlign.Start)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 14 }) {
            this.SectionTitle('03', '24 vp 磁贴实战', '同一枚 A3 放在 96 vp 天象磁贴里，只改不透明度；观察它和时间文字的主次。')
            Row({ space: 12 }) {
              Column({ space: 8 }) {
                this.Tile(1.0)
                Text('opacity 1.0').fontSize(10).fontColor(this.muted)
              }
              Column({ space: 8 }) {
                this.Tile(0.6)
                Text('opacity 0.6').fontSize(10).fontColor(this.muted)
              }
              Column({ space: 8 }) {
                this.Tile(0.4)
                Text('opacity 0.4').fontSize(10).fontColor(this.muted)
              }
            }
            .width('100%')
            .justifyContent(FlexAlign.Start)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          Column({ space: 8 }) {
            Text('判据')
              .fontSize(12)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.ink)
              .width('100%')
            Text('16 vp 仍能读出“方环 + S 缝”，24 vp 边缘不糊、不显厚重，磁贴里 0.6 以下不抢时间。三项都过，A3 转正；任何一项不过，A3 只留大尺寸，16/24 用 A 的光学加粗版。')
              .fontSize(11)
              .fontColor(this.muted)
              .lineHeight(18)
              .width('100%')
          }
          .width('100%')
          .padding(14)
          .backgroundColor(this.panel)
          .borderRadius(14)
          .border({ width: 1, color: this.line })
          .alignItems(HorizontalAlign.Start)

          Text('Shuyuan AgentOS · logo pixel acceptance · 2026-12-10')
            .fontSize(10)
            .fontColor('#5E6872')
            .width('100%')
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 40, bottom: 56 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.bg)
  }
}
