/**
 * 后端接口客户端：/garmin-dash/api/*
 * 鉴权：除 health / pair 外，一律带 X-Device-Key 请求头（配对一次后长期有效）
 */
import { http } from '@kit.NetworkKit';
import { DeviceStore } from './DeviceStore';
import { GarminLocalSource, localDate } from './GarminLocalSource';
import { fileIo } from '@kit.CoreFileKit';
import { Summary, Activity, ActivityDetail, Trend, PairResult, DshLink, ChatReply , HrvInfo , HrvRange , CurveData , ActivitiesWindow , BodyBattery , RouteData } from '../model/Types';

export class ApiError extends Error {
  code: number;

  constructor(code: number, message: string) {
    super(message);
    this.code = code;
  }
}

interface ChatBody {
  text: string;
  sessionId: string;
}

interface PairBody {
  pairCode: string;
}

const TIMEOUT_MS: number = 20000;

export class ApiClient {
  /** GET 结果短期缓存：同一活动重复进入详情时秒开（TTL 120 秒） */
  private static getCache: Map<string, string> = new Map();
  private static getCacheAt: Map<string, number> = new Map();
  private static readonly GET_TTL_MS: number = 120000;
  /** 免鉴权的连通性检查（用于配对前验证地址） */
  static async health(baseUrl: string): Promise<string> {
    const url = ApiClient.normalize(baseUrl) + '/garmin-dash/api/health';
    const req = http.createHttp();
    try {
      const res = await req.request(url, {
        method: http.RequestMethod.GET,
        usingProtocol: http.HttpProtocol.HTTP1_1,
        connectTimeout: TIMEOUT_MS,
        readTimeout: TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      });
      if (res.responseCode !== 200) {
        throw new ApiError(res.responseCode, 'HTTP ' + res.responseCode);
      }
      return res.result as string;
    } finally {
      req.destroy();
    }
  }

  /** 用一次性配对码换取长期设备密钥 */
  static async pair(baseUrl: string, pairCode: string): Promise<PairResult> {
    const url = ApiClient.normalize(baseUrl) + '/garmin-dash/api/pair';
    const req = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json' };
      const body: PairBody = { pairCode: pairCode };
      const res = await req.request(url, {
        method: http.RequestMethod.POST,
        usingProtocol: http.HttpProtocol.HTTP1_1,
        header: header,
        extraData: JSON.stringify(body),
        connectTimeout: TIMEOUT_MS,
        readTimeout: TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      });
      const text = res.result as string;
      if (res.responseCode !== 200) {
        throw new ApiError(res.responseCode, ApiClient.hint(res.responseCode, text));
      }
      return JSON.parse(text) as PairResult;
    } finally {
      req.destroy();
    }
  }

  static async getSummary(date: string): Promise<Summary> {
    const t = await ApiClient.authedGet('/garmin-dash/api/summary?date=' + date);
    return JSON.parse(t) as Summary;
  }

  static async getActivities(limit: number, offset: number): Promise<Activity[]> {
    const t = await ApiClient.authedGet('/garmin-dash/api/activities?limit=' + limit + '&offset=' + offset);
    return JSON.parse(t) as Activity[];
  }

  static async getActivityDetail(id: number): Promise<ActivityDetail> {
    const t = await ApiClient.authedGet('/garmin-dash/api/activity?id=' + id);
    return JSON.parse(t) as ActivityDetail;
  }

  /** 聚合接口：一次拿到 trend/summary/hrv/hrvRange/bodyBattery/activities ✓ */
  static async getBundle(days: number, date: string, parts: string): Promise<BundleResult> {
    const raw = await ApiClient.authedGet('/garmin-dash/api/bundle?days=' + days + '&date=' + date + '&parts=' + parts);
    return JSON.parse(raw) as BundleResult;
  }

  static async getTrend(days: number): Promise<Trend> {
    const t = await ApiClient.authedGet('/garmin-dash/api/trend?days=' + days);
    return JSON.parse(t) as Trend;
  }

  /** 取「DSH 对话」一次性配对链接（App 内直接打开即完成配对） */
  static async getDshLink(): Promise<DshLink> {
    const t = await ApiClient.authedGet('/garmin-dash/api/dsh-link');
    return JSON.parse(t) as DshLink;
  }
  /**
   * 内建聊天：把一条消息送进后端的固定持久会话，返回助手回复。
   * 后端保证工作区与权限档锁死，App 无法更改。
   */

  static async postChat(text: string, sessionId: string): Promise<ChatReply> {
    const t = await ApiClient.authedPost('/garmin-dash/api/chat', text, sessionId);
    return JSON.parse(t) as ChatReply;
  }
  private static async authedPost(path: string, text: string, sessionId: string): Promise<string> {
    const base = DeviceStore.getBaseUrl();
    if (base.length === 0) {
      throw new ApiError(0, '尚未配置服务器地址');
    }
    const key = DeviceStore.getDeviceKey();
    if (key.length === 0) {
      throw new ApiError(401, '尚未配对，请先在「我的」里配对');
    }
    const body: ChatBody = { text: text, sessionId: sessionId };
    const req = http.createHttp();
    try {
      const res = await req.request(base + path, {
        method: http.RequestMethod.POST,
        usingProtocol: http.HttpProtocol.HTTP1_1,
        header: { 'X-Device-Key': key, 'Content-Type': 'application/json' } as Record<string, string>,
        extraData: JSON.stringify(body),
        connectTimeout: TIMEOUT_MS,
        readTimeout: 240000,
        expectDataType: http.HttpDataType.STRING
      });
      const resText = res.result as string;
      if (res.responseCode !== 200) {
        throw new ApiError(res.responseCode, ApiClient.hint(res.responseCode, resText));
      }
      return resText;
    } finally {
      req.destroy();
    }
  }
  /** HRV（Garmin HRV Status）：单日 */
  static async getHrv(date: string): Promise<HrvInfo> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/hrv?date=' + date);
    return JSON.parse(txt) as HrvInfo;
  }

  /** HRV（Garmin HRV Status）：最近 N 天，一次请求 */
  static async getHrvRange(days: number): Promise<HrvRange> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/hrv-range?days=' + days);
    return JSON.parse(txt) as HrvRange;
  }

  /** 功率曲线聚合（后端算好）：一次请求 */
  static async getCurve(days: number): Promise<CurveData> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/curve?days=' + days);
    return JSON.parse(txt) as CurveData;
  }

  /** 活动列表（按天窗口：近 N 天全部，不按条数截断） */
  static async getActivitiesDays(days: number): Promise<Activity[]> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/activities?days=' + days);
    // 2026-12-31 修：后端返回 {days,from,count,scanned,activities} 包装；
    // 直连 tryLocal 返回纯 Activity[] → 之前 obj.activities 是 undefined → list.length 抛 TypeError → 活动页停在旧缓存。
    // 两种形态都接受（直连走数组，后端走包装）。
    const parsed = JSON.parse(txt) as Object;
    if (Array.isArray(parsed)) {
      return parsed as Activity[];
    }
    return (parsed as ActivitiesWindow).activities;
  }

  /** 身体电量（当日最高/最低）：后端走直连端点，summary 里那个字段恒为 null */
  static async getBodyBattery(date: string): Promise<BodyBattery> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/body-battery?date=' + date);
    return JSON.parse(txt) as BodyBattery;
  }

  /** 路线（后端抽稀后一次返回，缓存 6 小时） */
  /** 路线：失败自动重试（中继抖动时第二次基本都命中后端缓存） */
  static async getRouteRetry(id: number, points: number): Promise<RouteData> {
    let last: Error = new Error('路线加载失败');
    for (let i = 0; i < 3; i++) {
      try {
        return await ApiClient.getRoute(id, points);
      } catch (e) {
        last = e as Error;
        if (i < 2) {
          await new Promise<void>((resolve: () => void) => {
            setTimeout(() => { resolve(); }, 900);
          });
        }
      }
    }
    throw last;
  }

  static async getRoute(id: number, points: number): Promise<RouteData> {
    const txt = await ApiClient.authedGet('/garmin-dash/api/route?id=' + id + '&points=' + points);
    return JSON.parse(txt) as RouteData;
  }

  /**
   * 带鉴权的 GET。
   *
   * garminLocalFallback：正式版的**备用取数通道**——
   * 后端（公网中继/隧道）不通时，直接用手机内的 refresh_token 走佳明直连，
   * 结果序列化成同样的 JSON，因此所有视图无需任何改动。
   * 与本地版（com.atlas.garminlocal）共用同一套 GarminApi / GarminLocalSource。
   */
  /** 公网通道不可达标记：置位后在冷却期内直接走本地直连，避免每条请求白等 20 秒超时 */
  private static publicDown: boolean = false;
  private static publicDownAt: number = 0;
  private static readonly PUBLIC_RETRY_MS: number = 600000;

  /** 公网不可达判定：会话内标记 或 持久化的截止时间（AppStorage 跨重启） */
  private static directActive(now: number): boolean {
    if (ApiClient.publicDown && now - ApiClient.publicDownAt < ApiClient.PUBLIC_RETRY_MS) {
      return true;
    }
    const until = AppStorage.get<number>('garminDirectUntil') ?? 0;
    return until > now;
  }

  private static markDirect(): void {
    ApiClient.publicDown = true;
    ApiClient.publicDownAt = Date.now();
    AppStorage.setOrCreate<number>('garminDirectUntil', Date.now() + ApiClient.PUBLIC_RETRY_MS);
  }

  private static clearDirect(): void {
    ApiClient.publicDown = false;
    AppStorage.setOrCreate<number>('garminDirectUntil', 0);
  }

  /** 直连落盘缓存目录（Index 启动时注入 filesDir） */
  private static cacheDir: string = '';

  static setCacheDir(dir: string): void {
    ApiClient.cacheDir = dir;
  }

  private static cacheFile(path: string): string {
    let h = 5381;
    for (let i = 0; i < path.length; i++) {
      h = ((h * 33) + path.charCodeAt(i)) | 0;
    }
    return ApiClient.cacheDir + '/api-' + (h >>> 0).toString(16) + '_' + path.length + '.json';
  }

  /** 只缓存运动类数据（列表/详情/轨迹），与用户口径一致 */
  private static isSportPath(path: string): boolean {
    return path.indexOf('/garmin-dash/api/activity') >= 0
      || path.indexOf('/garmin-dash/api/activities') >= 0
      || path.indexOf('/garmin-dash/api/route') >= 0;
  }

  /** 后台写盘（fire-and-forget，纯异步，绝不阻塞 UI/请求返回） */
  private static diskWriteLater(path: string, text: string): void {
    try {
      if (ApiClient.cacheDir.length === 0 || !ApiClient.isSportPath(path) || text.length < 3) {
        return;
      }
      const file = ApiClient.cacheFile(path);
      fileIo.open(file, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
        .then((fh: fileIo.File) => {
          fileIo.write(fh.fd, text)
            .then(() => {})
            .catch(() => {})
            .finally(() => { fileIo.close(fh).catch(() => {}); });
        })
        .catch(() => {});
    } catch (e) {
      // 缓存失败绝不影响主流程
    }
  }

  /** 直连模式下先读盘（TTL 7 天），命中即秒开 */
  private static async diskRead(path: string): Promise<string> {
    try {
      if (ApiClient.cacheDir.length === 0 || !ApiClient.isSportPath(path)) {
        return '';
      }
      const file = ApiClient.cacheFile(path);
      const st = fileIo.statSync(file);
      if (Date.now() - (st.mtime * 1000) > 7 * 24 * 3600 * 1000) {
        return '';
      }
      const buf = await fileIo.readText(file);
      return buf.length > 2 ? buf : '';
    } catch (e) {
      return '';
    }
  }

  private static async authedGet(path: string): Promise<string> {
    const cachedText = ApiClient.getCache.get(path);
    if (cachedText !== undefined) {
      const at = ApiClient.getCacheAt.get(path);
      if (at !== undefined && Date.now() - at < ApiClient.GET_TTL_MS) {
        return cachedText;
      }
    }
    const base = DeviceStore.getBaseUrl();
    const key = DeviceStore.getDeviceKey();
    if (base.length === 0 || key.length === 0) {
      const local = await ApiClient.tryLocal(path);
      if (local !== null) {
        ApiClient.getCache.set(path, local);
        ApiClient.getCacheAt.set(path, Date.now());
        return local;
      }
      if (base.length === 0) {
        throw new ApiError(0, '尚未配置服务器地址');
      }
      throw new ApiError(401, '尚未配对，请先在「我的」里配对');
    }
    const nowMs = Date.now();
    if (ApiClient.directActive(nowMs)) {
      // 2026-12-31 修：列表接口不能用 7 天磁盘缓存“秒开”→ 会一直返回旧列表（今天新增的运动看不到）。
      // 列表（activities）一律先直连 Garmin 取最新；磁盘缓存只给详情/轨迹秒开，列表仅在直连失败时兜底。
      const listLike: boolean = path.indexOf('/garmin-dash/api/activities') >= 0;
      if (!listLike) {
        // 先读直连落盘缓存（运动数据秒开），再走本地直连
        const diskFast = await ApiClient.diskRead(path);
        if (diskFast !== '') {
          ApiClient.getCache.set(path, diskFast);
          ApiClient.getCacheAt.set(path, nowMs);
          return diskFast;
        }
      }
      const localFast = await ApiClient.tryLocal(path);
      if (localFast !== null) {
        ApiClient.getCache.set(path, localFast);
        ApiClient.getCacheAt.set(path, nowMs);
        ApiClient.diskWriteLater(path, localFast);
        return localFast;
      }
      if (listLike) {
        // 直连失败才用旧磁盘列表兜底（至少比空列表强）
        const diskFallback = await ApiClient.diskRead(path);
        if (diskFallback !== '') {
          ApiClient.getCache.set(path, diskFallback);
          ApiClient.getCacheAt.set(path, nowMs);
          return diskFallback;
        }
      }
      // 本地源不覆盖该接口（如 route/dsh-link）→ 仍走网络
      ApiClient.clearDirect();
    }
    const req = http.createHttp();
    try {
      const header: Record<string, string> = { 'Content-Type': 'application/json', 'X-Device-Key': key };
      const res = await req.request(base + path, {
        method: http.RequestMethod.GET,
        usingProtocol: http.HttpProtocol.HTTP1_1,
        header: header,
        connectTimeout: TIMEOUT_MS,
        readTimeout: TIMEOUT_MS,
        expectDataType: http.HttpDataType.STRING
      });
      const text = res.result as string;
      if (res.responseCode !== 200) {
        throw new ApiError(res.responseCode, ApiClient.hint(res.responseCode, text));
      }
      ApiClient.clearDirect();
      ApiClient.getCache.set(path, text);
      ApiClient.getCacheAt.set(path, Date.now());
      ApiClient.diskWriteLater(path, text);
      return text;
    } catch (e) {
      // 网络类失败（超时/拒绝/5xx/中继）→ 置粘滞标记；业务 4xx 说明后端可达，不置
      if (!(e instanceof ApiError) || (e as ApiError).code >= 500 || (e as ApiError).code === 0) {
        ApiClient.markDirect();
      }
      // 后端不通（隧道抖动 / PC 离线 / 中继 503）→ 直连佳明
      const local = await ApiClient.tryLocal(path);
      if (local !== null) {
        ApiClient.getCache.set(path, local);
        ApiClient.getCacheAt.set(path, Date.now());
        ApiClient.diskWriteLater(path, local);
        return local;
      }
      throw e as Error;
    } finally {
      req.destroy();
    }
  }

  /** 从查询串取参数 */
  private static queryValue(path: string, key: string): string {
    const q: number = path.indexOf('?');
    if (q < 0) {
      return '';
    }
    const parts: string[] = path.substring(q + 1).split('&');
    for (const part of parts) {
      const eq: number = part.indexOf('=');
      if (eq > 0 && part.substring(0, eq) === key) {
        return decodeURIComponent(part.substring(eq + 1));
      }
    }
    return '';
  }

  /**
   * 后端路径 → 直连佳明（备用取数通道）。返回 JSON 文本；无对应实现返回 null。
   * 内部异常一律吞掉返回 null，让调用方给出最终错误文案。
   */
  private static async tryLocal(path: string): Promise<string | null> {
    try {
      const prefix: string = '/garmin-dash/api/';
      if (!path.startsWith(prefix)) {
        return null;
      }
      const rest: string = path.substring(prefix.length);
      const name: string = rest.split('?')[0];
      if (name === 'summary') {
        const date: string = ApiClient.queryValue(path, 'date');
        const d: string = date.length > 0 ? date : localDate(new Date());
        return JSON.stringify(await GarminLocalSource.summary(d));
      }
      if (name === 'activities') {
        const days: string = ApiClient.queryValue(path, 'days');
        if (days.length > 0) {
          return JSON.stringify(await GarminLocalSource.activitiesDays(Number(days)));
        }
        const limit: number = Number(ApiClient.queryValue(path, 'limit'));
        const offset: number = Number(ApiClient.queryValue(path, 'offset'));
        return JSON.stringify(await GarminLocalSource.activities(
          limit > 0 ? limit : 20, offset > 0 ? offset : 0));
      }
      if (name === 'activity') {
        const id: number = Number(ApiClient.queryValue(path, 'id'));
        if (id <= 0) {
          return null;
        }
        const detail = await GarminLocalSource.activityDetail(id);
        const merged = JSON.parse(JSON.stringify(detail)) as Record<string, Object>;
        const curve = await GarminLocalSource.powerCurveRaw(id);
        const ck: string[] = Object.keys(curve);
        for (const k of ck) {
          merged[k] = curve[k];
        }
        return JSON.stringify(merged);
      }
      if (name === 'trend') {
        const days: number = Number(ApiClient.queryValue(path, 'days'));
        return JSON.stringify(await GarminLocalSource.trend(days > 0 ? days : 30));
      }
      if (name === 'curve') {
        const days: number = Number(ApiClient.queryValue(path, 'days'));
        return JSON.stringify(await GarminLocalSource.curve(days > 0 ? days : 90));
      }
      if (name === 'hrv') {
        const date: string = ApiClient.queryValue(path, 'date');
        const d: string = date.length > 0 ? date : localDate(new Date());
        return JSON.stringify(await GarminLocalSource.hrv(d));
      }
      if (name === 'hrv-range') {
        const days: number = Number(ApiClient.queryValue(path, 'days'));
        return JSON.stringify(await GarminLocalSource.hrvRange(days > 0 ? days : 14));
      }
      if (name === 'body-battery') {
        const date: string = ApiClient.queryValue(path, 'date');
        const d: string = date.length > 0 ? date : localDate(new Date());
        return JSON.stringify(await GarminLocalSource.bodyBattery(d));
      }
      if (name === 'bundle') {
        // 首页/趋势页走聚合接口 /api/bundle；此前 tryLocal 没有 bundle 分支 →
        // 直连模式下 bundle 返回 null，首页所有数据都拿不到（运动页走 /activities 有直连分支，所以正常）。
        // 这里按后端 routes.mjs endpoints.bundle 的同款契约在本地拼装：
        //   parts=home  → trend / summary / hrv / bodyBattery
        //   parts=extra → activities / curve / hrvRange（recovery 本地无源 → 记 partial）
        //   parts=all   → 两边都要
        const days: number = Number(ApiClient.queryValue(path, 'days')) || 30;
        const d0: string = ApiClient.queryValue(path, 'date');
        const date: string = d0.length > 0 ? d0 : localDate(new Date());
        const partsRaw: string = ApiClient.queryValue(path, 'parts') || 'home';
        const wantHome: boolean = partsRaw === 'all' || partsRaw === 'home';
        const wantExtra: boolean = partsRaw === 'all' || partsRaw === 'extra';
        const partial: string[] = [];
        const b: BundleResult = { date: date, days: days, partial: partial };
        const jobs: Promise<void>[] = [];
        if (wantHome) {
          jobs.push(GarminLocalSource.trend(days)
            .then((v: Trend) => { b.trend = v; }).catch(() => { partial.push('trend'); }));
          jobs.push(GarminLocalSource.summary(date)
            .then((v: Summary) => { b.summary = v; }).catch(() => { partial.push('summary'); }));
          jobs.push(GarminLocalSource.hrv(date)
            .then((v: HrvInfo) => { b.hrv = v; }).catch(() => { partial.push('hrv'); }));
          jobs.push(GarminLocalSource.bodyBattery(date)
            .then((v: BodyBattery) => { b.bodyBattery = v; }).catch(() => { partial.push('bodyBattery'); }));
        }
        if (wantExtra) {
          jobs.push(GarminLocalSource.activitiesDays(days)
            .then((v: Activity[]) => { b.activities = v; }).catch(() => { partial.push('activities'); }));
          jobs.push(GarminLocalSource.curve(days)
            .then((v: CurveData) => { b.curve = v; }).catch(() => { partial.push('curve'); }));
          jobs.push(GarminLocalSource.hrvRange(14)
            .then((v: HrvRange) => { b.hrvRange = v; }).catch(() => { partial.push('hrvRange'); }));
          partial.push('recovery');
        }
        await Promise.all(jobs);
        return JSON.stringify(b);
      }
      return null;
    } catch (e) {
      return null;
    }
  }

  static friendly(e: Object): string {
    const m = (e as Error).message ?? '';
    if (m.indexOf('HTTP2') >= 0 || m.indexOf('framing') >= 0) {
      return '网络协议协商失败（已自动改用 HTTP/1.1，请重装最新版 App）';
    }
    if (m.indexOf('timeout') >= 0 || m.indexOf('Timeout') >= 0) {
      return '网络超时：检查手机网络，或稍后重试';
    }
    if (m.indexOf('2300') >= 0 || m.indexOf('resolve') >= 0) {
      return '无法连接服务器：检查地址是否正确、电脑端分身是否在运行';
    }
    return '网络请求失败：' + m;
  }

  private static hint(code: number, body: string): string {
    if (code === 401) {
      return '未授权（设备密钥失效或未配对）';
    }
    if (code === 503) {
      return '上游（佳明）暂时不可用，稍后重试';
    }
    return 'HTTP ' + code + '：' + body;
  }

  private static normalize(url: string): string {
    let u = url.trim();
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }
}


/** 聚合响应（各段可选，partial 标记失败的段） */
export interface RecoverySeries {
  days: string[];
  vals: number[];
}

export interface BundleResult {
  date: string;
  days: number;
  partial: string[];
  trend?: Trend;
  summary?: Summary;
  hrv?: HrvInfo;
  hrvRange?: HrvRange;
  curve?: CurveData;
  bodyBattery?: BodyBattery;
  activities?: Activity[];
  /** 近 N 天静息心率（后端 /api/bundle?parts=extra 一次性下发） */
  recovery?: RecoverySeries;
}
