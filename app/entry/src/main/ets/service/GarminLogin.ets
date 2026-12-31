/**
 * Garmin 登录（App 内直接登录佳明账号，不依赖 PC 配对）—— 2026-12-31
 *
 * 流程复刻后端插件 lib/auth.js 的旧版 SSO 表单流（已实测端点可用）：
 *   1. GET  https://sso.garmin.com/sso/embed            （先拿 cookie）
 *   2. GET  https://sso.garmin.com/sso/signin           （抓 _csrf）
 *   3. POST https://sso.garmin.com/sso/signin  username/password/_csrf → 返回 HTML
 *        - HTML 里含 ticket=ST-...  → 直接换 token
 *        - HTML 里含 mfaMethod / mfa-code → 需要验证码：
 *            a) POST /sso/verifyMFA/mfaCode          （email/sms 且未发过验证码时）
 *            b) 用户输入后 POST /sso/verifyMFA/loginEnterMfaCode
 *   4. POST https://diauth.garmin.com/di-oauth2-service/oauth/token
 *        grant_type=https://connectapi.garmin.com/di-oauth2-service/oauth/grant/service_ticket
 *        service_ticket=ST-...   service_url=https://sso.garmin.com/sso/embed
 *        Authorization: Basic base64(GC_CLIENT_ID + ':')
 *      → access_token / refresh_token / expires_in / refresh_token_expires_in
 *   5. 存 DeviceStore（garminToken/Exp/RefreshToken/RefreshExp），清 GarminApi 内存缓存
 *
 * 账号密码只在本次登录请求里用，不落盘、不打印。
 */
import { http } from '@kit.NetworkKit';
import { DeviceStore } from './DeviceStore';
import { GarminApi, garminNativeHeaders, GC_CLIENT_ID, toBase64 } from './GarminApi';

const UA: string = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const SSO: string = 'https://sso.garmin.com';
const EMBED: string = SSO + '/sso/embed';
const SIGNIN: string = SSO + '/sso/signin';
const DI_TOKEN: string = 'https://diauth.garmin.com/di-oauth2-service/oauth/token';
const DI_GRANT: string = 'https://connectapi.garmin.com/di-oauth2-service/oauth/grant/service_ticket';
const CSRF_RE: RegExp = /name=["']_csrf["']\s+value=["'](.+?)["']/i;
const TICKET_RE: RegExp = /(?:[?&]|&amp;)ticket=(ST-[^"&\s<]+)/i;
const MFA_METHOD_RE: RegExp = /(?:var|let|const)\s+mfaMethod\s*=\s*["']\s*([^"'\s][^"']*)["']\s*;?/i;

/** 登录结果：status = done | mfa | error */
export interface GarminLoginOutcome {
  status: string;
  message: string;
  mfaMethod: string;
  codeSentTo: string;
}

interface DiTokenResp {
  access_token?: string;
  refresh_token?: string;
  expires_in?: number;
  refresh_token_expires_in?: number;
}

export class GarminLoginSession {
  private req: http.HttpRequest = http.createHttp();
  private csrf: string = '';
  private mfaMethod: string = '';
  private customerGuid: string = '';
  private mfaClientId: string = '';
  private mfaLocale: string = '';
  private codeSentTo: string = '';
  private signinQuery: string = '';

  private outcome(status: string, message: string): GarminLoginOutcome {
    return { status: status, message: message, mfaMethod: this.mfaMethod, codeSentTo: this.codeSentTo };
  }

  private async call(url: string, body: string, headers: Record<string, string>): Promise<http.HttpResponse> {
    if (body.length > 0) {
      return await this.req.request(url, {
        method: http.RequestMethod.POST,
        header: headers,
        connectTimeout: 20000,
        readTimeout: 30000,
        expectDataType: http.HttpDataType.STRING,
        extraData: body
      });
    }
    return await this.req.request(url, {
      method: http.RequestMethod.GET,
      header: headers,
      connectTimeout: 20000,
      readTimeout: 30000,
      expectDataType: http.HttpDataType.STRING
    });
  }

  private mfaVar(html: string, name: string): string {
    const re = new RegExp('(?:var|let|const)\\s+' + name + '\\s*=\\s*["\']([^"\']*)["\']');
    const m = re.exec(html);
    return m === null ? '' : m[1];
  }

  /** 第 1 步：账号密码登录。返回 done（已登录）/ mfa（要验证码）/ error */
  async begin(username: string, password: string): Promise<GarminLoginOutcome> {
    try {
      this.req.enableAutoCookie(true);
      const u: string = username.trim();
      if (u.length === 0 || password.length === 0) {
        return this.outcome('error', '请输入佳明账号和密码');
      }
      // 1) 先访问 embed 拿 cookie
      await this.call(EMBED + '?clientId=GarminConnect&locale=en&service=' + encodeURIComponent('https://connect.garmin.com/modern'),
        '', { 'User-Agent': UA });
      // 2) signin 页 + _csrf
      this.signinQuery = 'id=gauth-widget&embedWidget=true&locale=en&gauthHost=' + encodeURIComponent(EMBED)
        + '&clientId=GarminConnect&service=' + encodeURIComponent(EMBED)
        + '&source=' + encodeURIComponent(EMBED)
        + '&redirectAfterAccountLoginUrl=' + encodeURIComponent(EMBED)
        + '&redirectAfterAccountCreationUrl=' + encodeURIComponent(EMBED);
      const page = await this.call(SIGNIN + '?' + this.signinQuery, '',
        { 'User-Agent': UA, 'Referer': EMBED });
      const html: string = typeof page.result === 'string' ? page.result : '';
      const cm = CSRF_RE.exec(html);
      if (cm === null) {
        return this.outcome('error', '未找到 Garmin SSO 表单（页面可能已变更），HTTP ' + page.responseCode);
      }
      this.csrf = cm[1];
      // 3) 等 3~8 秒再提交（Garmin 对自动提交限速很严）
      const delay: number = 3000 + Math.floor(Math.random() * 5000);
      await new Promise<void>((resolve: () => void) => { setTimeout(resolve, delay); });
      // 4) 提交账号密码
      const body: string = 'username=' + encodeURIComponent(u) + '&password=' + encodeURIComponent(password)
        + '&embed=true&_csrf=' + encodeURIComponent(this.csrf);
      const res = await this.call(SIGNIN + '?' + this.signinQuery, body, {
        'User-Agent': UA,
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': SSO,
        'Referer': SIGNIN,
        'Dnt': '1'
      });
      return await this.handleHtml(res, false);
    } catch (e) {
      const er = e as Error;
      return this.outcome('error', '登录请求失败：' + (er.message === undefined ? String(e) : er.message));
    }
  }

  /** 处理 SSO 响应 HTML：有 ticket → 换 token；有 MFA 字段 → 要验证码；否则报错 */
  private async handleHtml(res: http.HttpResponse, afterMfa: boolean): Promise<GarminLoginOutcome> {
    const html: string = typeof res.result === 'string' ? res.result : '';
    if (res.responseCode === 429) {
      return this.outcome('error', 'Garmin 限流了，请等一会儿再试');
    }
    if (res.responseCode < 200 || res.responseCode >= 300) {
      return this.outcome('error', 'Garmin SSO HTTP ' + res.responseCode);
    }
    const tm = TICKET_RE.exec(html);
    if (tm !== null) {
      return await this.finish(tm[1]);
    }
    if (afterMfa) {
      return this.outcome('error', '验证码未通过，请重新获取验证码再试');
    }
    const mm = MFA_METHOD_RE.exec(html);
    const hasMfa: boolean = mm !== null || html.indexOf('mfa-code') >= 0;
    if (hasMfa) {
      this.mfaMethod = mm === null ? '' : mm[1].trim();
      this.customerGuid = this.mfaVar(html, 'customerGuid');
      this.mfaClientId = this.mfaVar(html, 'clientId');
      this.mfaLocale = this.mfaVar(html, 'locale');
      this.codeSentTo = this.mfaVar(html, 'codeSentTo');
      const cm = CSRF_RE.exec(html);
      if (cm !== null) {
        this.csrf = cm[1];
      }
      // email/sms 且还没发过验证码 → 请求发送
      if ((this.mfaMethod === 'email' || this.mfaMethod === 'sms') && this.codeSentTo.length === 0) {
        try {
          await this.call(SSO + '/sso/verifyMFA/mfaCode?clientId=' + encodeURIComponent(this.mfaClientId),
            JSON.stringify({
              'customerGuid': this.customerGuid,
              'mfaMethod': this.mfaMethod,
              'locale': this.mfaLocale
            }),
            {
              'User-Agent': UA,
              'Content-Type': 'application/json',
              'Accept': 'application/json, text/plain, */*',
              'Referer': SIGNIN
            });
        } catch (e) {
          // 发送验证码失败不致命：页面里可能已经发过
        }
      }
      const hint: string = this.codeSentTo.length > 0 ? ('验证码已发送到 ' + this.codeSentTo) : '';
      return this.outcome('mfa', hint.length > 0 ? hint : ('Garmin 需要验证码（方式：' + (this.mfaMethod.length > 0 ? this.mfaMethod : '验证')));
    }
    if (html.toLowerCase().indexOf('incorrect') >= 0) {
      return this.outcome('error', '佳明账号或密码不正确');
    }
    return this.outcome('error', '登录未成功：Garmin 未返回 ticket（账号、密码或验证方式可能不被支持）');
  }

  /** 第 2 步：提交用户输入的 MFA 验证码 */
  async submitMfa(code: string): Promise<GarminLoginOutcome> {
    try {
      const c: string = code.trim();
      if (c.length === 0) {
        return this.outcome('error', '请输入验证码');
      }
      const body: string = 'mfa-code=' + encodeURIComponent(c) + '&embed=true&_csrf=' + encodeURIComponent(this.csrf)
        + '&fromPage=setupEnterMfaCode';
      const res = await this.call(SSO + '/sso/verifyMFA/loginEnterMfaCode?' + this.signinQuery, body, {
        'User-Agent': UA,
        'Content-Type': 'application/x-www-form-urlencoded',
        'Origin': SSO,
        'Referer': SIGNIN,
        'Dnt': '1'
      });
      return await this.handleHtml(res, true);
    } catch (e) {
      const er = e as Error;
      return this.outcome('error', '验证码请求失败：' + (er.message === undefined ? String(e) : er.message));
    }
  }

  /** 第 3 步：用 service ticket 换 DI token 并保存 */
  private async finish(ticket: string): Promise<GarminLoginOutcome> {
    try {
      const h: Record<string, string> = garminNativeHeaders();
      h['Accept'] = 'application/json';
      h['Authorization'] = 'Basic ' + toBase64(GC_CLIENT_ID + ':');
      h['Content-Type'] = 'application/x-www-form-urlencoded';
      const body: string = 'client_id=' + encodeURIComponent(GC_CLIENT_ID)
        + '&service_ticket=' + encodeURIComponent(ticket)
        + '&grant_type=' + encodeURIComponent(DI_GRANT)
        + '&service_url=' + encodeURIComponent(EMBED);
      const res = await this.call(DI_TOKEN, body, h);
      const txt: string = typeof res.result === 'string' ? res.result : '';
      if (res.responseCode !== 200) {
        return this.outcome('error', 'DI 换取 token 失败 HTTP ' + res.responseCode + '：' + txt.substring(0, 120));
      }
      const parsed = JSON.parse(txt) as DiTokenResp;
      const at: string = parsed.access_token === undefined ? '' : parsed.access_token;
      const rt: string = parsed.refresh_token === undefined ? '' : parsed.refresh_token;
      if (at.length === 0 || rt.length === 0) {
        return this.outcome('error', 'Garmin 返回的 token 为空');
      }
      const now: number = Date.now();
      const aIn: number = parsed.expires_in === undefined ? 3600 : parsed.expires_in;
      const rIn: number = parsed.refresh_token_expires_in === undefined ? 0 : parsed.refresh_token_expires_in;
      DeviceStore.setGarminToken(at);
      DeviceStore.setGarminTokenExp(now + aIn * 1000);
      DeviceStore.setGarminRefreshToken(rt);
      DeviceStore.setGarminRefreshExp(rIn > 0 ? now + rIn * 1000 : 0);
      GarminApi.resetAccessCache();

      let name: string = '';
      try {
        const prof: string = await GarminApi.get('/userprofile-service/socialProfile');
        const pj = JSON.parse(prof) as Record<string, Object>;
        if (typeof pj['displayName'] === 'string') {
          name = pj['displayName'] as string;
        }
      } catch (e2) {
        // 取不到名字也不算失败：token 已保存
      }
      return this.outcome('done', '已登录佳明 ✓' + (name.length > 0 ? ('（' + name + '）') : '') + '，本地直连已可用');
    } catch (e) {
      const er = e as Error;
      return this.outcome('error', 'token 交换失败：' + (er.message === undefined ? String(e) : er.message));
    }
  }
}
