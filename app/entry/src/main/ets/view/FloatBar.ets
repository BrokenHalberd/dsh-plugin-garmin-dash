/**
 * 底部页签项（Tabs 自定义 TabBar 的单个页签，对齐 AppGallery 系统 Dock 观感）。
 *
 * ── 架构变迁：Swiper+FloatBar 整条 Dock → Tabs+barFloatingStyle ─────────────
 * 旧方案把 Dock 做成 Stack 里悬浮的普通 Row 并直接挂 systemMaterial，
 * 代码完全符合官方指南，但真机 hilog 证实被框架拒绝激活：
 *   `W C03900/.../Ace: Material inactive: out of scope.
 *    Use component in navigation title bar or Tabbar.`
 * 即 ArkUI（HarmonyOS 7.0）把沉浸式系统材质限定在 Navigation 标题栏 /
 * TabBar 作用域内，普通容器（Stack/Row/Column…）一律不激活——这是
 * 「代码全对但真机无光感」的根因。
 * 新方案由 pages/Index.ets 的 Tabs + barFloatingStyle（API 26）承载悬浮
 * 胶囊形态与背板沉浸材质（TabBar 作用域 ✓），本组件退化为「单个页签项」：
 *   · 选中态：accent 图标/文字 + 浅色内嵌胶囊（#2EFFFFFF ≈ 18% 白）；
 *   · 点击切页由 Tabs 原生处理（tabBar 位置点击即切对应 TabContent），
 *     不再自写 onClick / changeIndex；
 *   · 高亮刷新沿用 @Consume('currentTab') 跨组件传递——@Builder 渲染缓存
 *     会导致「点击能切页、高亮不跟随」（旧方案踩坑），独立组件 + @Consume 可靠。
 *
 * ── 胶囊宽度（真机调试结论，勿回退）──────────────────────────────────────
 * TabBar 给每个页签一个等宽槽位（真机实测约 94vp），但自定义 tabBar 内容
 * 默认按内容收缩：只写 Flex 时胶囊宽度 = 图标/文字宽度（真机实测仅 74px 的
 * 窄竖条），高亮完全不像胶囊。旧 FloatBar 靠 .layoutWeight(1) 撑满，重写成
 * TabItem 时丢失了宽度约束。修复方式：
 *   外层 Column width('100%') 占满槽位 + padding 留胶囊间隙，
 *   内层 Flex width('100%') 横向铺满成真正的胶囊。
 * 高度同理受槽位约束（真机实测槽位高约 56vp）：胶囊 52vp + 上下 padding 6vp
 * = 58vp 会超槽位，底部 padding 被压缩成 0、胶囊贴底导致下缘圆角被裁。
 * 修复：胶囊降到 50vp + 上下各 2vp = 54vp < 56vp，并加 justifyContent Center
 * 垂直居中 —— 上下各留 ~1vp，胶囊完全落在槽位内、圆角不被裁剪。
 */
import { LengthMetrics } from '@kit.ArkUI';

export interface TabDef {
  title: string;
  icon: Resource;
  idx: number;
}

@Component
export struct TabItem {
  /** 页签静态定义（标题/图标/索引），由 Index 的 tabs() 传入，构造后不变 */
  itemDef: TabDef = { title: '', icon: $r('sys.symbol.bolt_filled_on_circle'), idx: 0 };
  /** 当前选中页签（Index @Provide），变化时本组件可靠重渲染 */
  @Consume('currentTab') currentTab: number;

  build() {
    // 外层 Column：占满系统页签槽位；padding 即胶囊与槽位边缘的间隙
    Column() {
      Flex({
        direction: FlexDirection.Column,
        justifyContent: FlexAlign.Center,
        alignItems: ItemAlign.Center,
        space: { main: LengthMetrics.vp(3) }
      }) {
        SymbolGlyph(this.itemDef.icon)
          .fontSize(21)
          .fontColor([this.currentTab === this.itemDef.idx ? $r('app.color.accent') : $r('app.color.text_tertiary')])
          .renderingStrategy(SymbolRenderingStrategy.MULTIPLE_OPACITY)
          .scale({ x: this.currentTab === this.itemDef.idx ? 1.12 : 1, y: this.currentTab === this.itemDef.idx ? 1.12 : 1 })
          .translate({ y: this.currentTab === this.itemDef.idx ? -1 : 0 })
          .animation({ duration: 320, curve: Curve.Friction })

        Text(this.itemDef.title)
          .fontSize(10)
          .fontColor(this.currentTab === this.itemDef.idx ? $r('app.color.accent') : $r('app.color.text_tertiary'))
          .fontWeight(this.currentTab === this.itemDef.idx ? FontWeight.Medium : FontWeight.Normal)
      }
      // width('100%') 是本修复的关键：撑满外层减 padding 后的宽度，
      // 胶囊才能横向铺满槽位（缺省按内容收缩成窄竖条）
      .width('100%')
      // 高度 44vp：槽位实测 ≈52vp，44vp 胶囊 + 上下各 2vp padding = 48vp ≤ 52vp，留约 4vp 余量。
      // 之前设 50vp + 6vp padding = 54vp 溢出槽位，底部 padding 被吃光、胶囊贴底→下缘圆角被裁
      // （真机实测该版本 Flex 底部与槽位底边完全齐平，见文件头注释）。
      .height(44)
      .borderRadius(100)
      // 选中高亮胶囊：半透明白叠在系统材质背板上形成内嵌胶囊；未选中透明。
      // 纯视觉属性，不影响点击/切换（切换由 Tabs 原生 tabBar 点击处理）。
      .backgroundColor(this.currentTab === this.itemDef.idx ? '#2EFFFFFF' : Color.Transparent)
      .animation({ duration: 320, curve: Curve.Friction })
    }
    .width('100%')
    // justifyContent Center：44+4=48vp 内容垂直居中在 ≈52vp 槽位内，上下各留约 2vp，
    // 胶囊完全浮在槽位里、底边留有间隙 → 下缘圆角不被裁剪。padding 是胶囊与槽位的水平间隙。
    .justifyContent(FlexAlign.Center)
    .padding({ left: 4, right: 4, top: 2, bottom: 2 })
  }
}
