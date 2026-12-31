import { router } from '@kit.ArkUI';
import { GarminLoginSession, GarminLoginOutcome } from '../service/GarminLogin';

/**
 * App 内登录佳明（2026-12-31 新增）—— 不经过 PC 配对，登录后本地直连即可拿数据。
 * 账号密码只用于本次 Garmin SSO 请求，不落盘；MFA 验证码在同一页输入。
 */
@Entry
@Component
struct GarminLoginPage {
  @State username: string = '';
  @State password: string = '';
  @State code: string = '';
  @State needMfa: boolean = false;
  @State busy: boolean = false;
  @State msg: string = '';
  @State mfaHint: string = '';
  @State ok: boolean = false;
  private session: GarminLoginSession | null = null;
  @StorageProp('topRectHeight') topInset: number = 0;
  @StorageProp('bottomRectHeight') bottomInset: number = 0;

  private apply(out: GarminLoginOutcome): void {
    this.busy = false;
    if (out.status === 'mfa') {
      this.needMfa = true;
      this.mfaHint = out.message;
      this.msg = out.message;
    } else if (out.status === 'done') {
      this.ok = true;
      this.msg = out.message;
      setTimeout(() => { router.back(); }, 1200);
    } else {
      this.msg = out.message;
    }
  }

  private async doLogin(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    this.ok = false;
    this.msg = '正在登录 Garmin…（提交前会等 3–8 秒，防限速）';
    if (this.session === null) {
      this.session = new GarminLoginSession();
    }
    const out: GarminLoginOutcome = await this.session.begin(this.username, this.password);
    this.password = '';
    this.apply(out);
  }

  private async doMfa(): Promise<void> {
    if (this.busy || this.session === null) {
      return;
    }
    this.busy = true;
    this.msg = '正在验证…';
    const out: GarminLoginOutcome = await this.session.submitMfa(this.code);
    this.apply(out);
  }

  build() {
    Column() {
      Row() {
        Button('‹ 返回').fontSize(13).height(32)
          .backgroundColor($r('app.color.chip_background')).fontColor($r('app.color.text_primary'))
          .onClick(() => { router.back(); })
        Text('登录佳明').fontSize(18).fontWeight(FontWeight.Bold).margin({ left: 12 })
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 8 + this.topInset, bottom: 8 })

      Scroll() {
        Column({ space: 10 }) {
          Text('用佳明账号登录后，运动数据可以直接从佳明云端读取（本地直连），不需要再和电脑配对。')
            .fontSize(12).fontColor($r('app.color.text_secondary')).width('100%')

          Text('佳明账号（邮箱）').fontSize(12).fontColor($r('app.color.text_secondary')).width('100%')
          TextInput({ text: this.username, placeholder: 'you@example.com' })
            .type(InputType.Email)
            .width('100%')
            .onChange((v: string) => { this.username = v; })

          Text('佳明密码').fontSize(12).fontColor($r('app.color.text_secondary')).width('100%')
          TextInput({ text: this.password, placeholder: '只用于本次登录，不会保存' })
            .type(InputType.Password)
            .width('100%')
            .onChange((v: string) => { this.password = v; })

          if (!this.needMfa) {
            Button(this.busy ? '登录中…' : '登录佳明')
              .width('100%')
              .enabled(!this.busy)
              .onClick(() => { this.doLogin(); })
          } else {
            Text(this.mfaHint).fontSize(12).fontColor($r('app.color.accent')).width('100%')
            Text('验证码').fontSize(12).fontColor($r('app.color.text_secondary')).width('100%')
            TextInput({ text: this.code, placeholder: '邮箱/短信里的验证码' })
              .width('100%')
              .onChange((v: string) => { this.code = v; })
            Button(this.busy ? '验证中…' : '提交验证码')
              .width('100%')
              .enabled(!this.busy)
              .onClick(() => { this.doMfa(); })
          }

          if (this.msg.length > 0) {
            Text(this.msg)
              .fontSize(12)
              .fontColor(this.ok ? $r('app.color.success') : $r('app.color.danger'))
              .width('100%')
          }

          Text('安全说明：账号密码只用于向 sso.garmin.com 发起登录，不写入本地存储；登录得到的佳明令牌（与配对时相同的 DI token）保存在本机「我的」配置里。')
            .fontSize(10).fontColor($r('app.color.text_hint')).width('100%')
        }
        .width('100%')
        .padding({ left: 14, right: 14, top: 8, bottom: 20 })
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .padding({ bottom: this.bottomInset })
    .backgroundColor($r('app.color.card_background_blur'))
  }
}
