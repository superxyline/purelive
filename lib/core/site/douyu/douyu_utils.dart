import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:pure_live/common/services/settings/cookie_value.dart';
import 'package:pure_live/common/services/settings_service.dart';

/// 斗鱼登录态，供账号页展示与续期判定使用。
enum DouyuSessionState {
  /// 完全没填 cookie
  none,

  /// 有 cookie 但没有会话令牌（只有设备号，等于未登录）
  guest,

  /// 登录有效
  valid,

  /// 已过期，但手上还有 LTP0 + dy_did，可以静默续期
  expiredRefreshable,

  /// 已过期且无法续期，只能重新登录
  expired,
}

/// 续期过程中下发的单个长期 cookie，带作用域与有效期，用于逐跳决定是否回发。
///
/// 顶层私有类：Dart 不支持类内嵌套类声明。
class _IssuedCookie {
  const _IssuedCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.path,
    required this.hostOnly,
    this.expires,
  });

  final String name;
  final String value;
  final String domain;
  final String path;
  final bool hostOnly;
  final DateTime? expires;

  bool matches(Uri uri, DateTime now) =>
      (uri.host == domain || (!hostOnly && uri.host.endsWith('.$domain'))) &&
      (uri.path == path || uri.path.startsWith(path.endsWith('/') ? path : '$path/')) &&
      expires?.isAfter(now) != false;
}

class DouyuUtils {
  static const String defaultDeviceId = '10000000000000000000000000001501';
  static const String _apiDouyuEnc = 'https://www.douyu.com/wgapi/livenc/liveweb/websec/getEncryption';
  static const int _expirySafetySeconds = 30;
  static const int _maximumCacheAgeSeconds = 5 * 60;
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/128.0.0.0 Safari/537.36';

  static Map<String, dynamic> _encKey = <String, dynamic>{};
  static Future<void>? _encKeyRefresh;
  static int? _encKeyFetchedAtSeconds;
  static final String _sessionDeviceId = generateDeviceId();

  static String get deviceId => _sessionDeviceId;

  static int _nowSeconds() => DateTime.now().millisecondsSinceEpoch ~/ 1000;

  /// Validates the server encryption descriptor using second-based Unix time.
  static bool isEncryptionKeyUsable(
    Map<String, dynamic> value, {
    required int nowSeconds,
    int safetySeconds = _expirySafetySeconds,
  }) {
    final expiresAt = _asInt(value['expire_at']);
    final encTime = _asInt(value['enc_time']);
    return expiresAt != null &&
        expiresAt > nowSeconds + safetySeconds &&
        encTime != null &&
        encTime > 0 &&
        encTime <= 16 &&
        _nonEmpty(value['key']) &&
        _nonEmpty(value['rand_str']) &&
        _nonEmpty(value['enc_data']);
  }

  static bool _isCachedEncryptionKeyUsable(int nowSeconds, {String? guestDid}) {
    final fetchedAt = _encKeyFetchedAtSeconds;
    final expectedDid = guestDid ?? effectiveDeviceId();
    return fetchedAt != null &&
        _encKeyDeviceId == expectedDid &&
        nowSeconds - fetchedAt < _maximumCacheAgeSeconds &&
        isEncryptionKeyUsable(_encKey, nowSeconds: nowSeconds);
  }

  static Future<void> _encKeyUpdate({bool forceRefresh = false, String? guestDid}) async {
    final nowSeconds = _nowSeconds();
    if (!forceRefresh && _isCachedEncryptionKeyUsable(nowSeconds, guestDid: guestDid)) return;

    final activeRefresh = _encKeyRefresh;
    if (activeRefresh != null) {
      await activeRefresh;
      if (_isCachedEncryptionKeyUsable(_nowSeconds(), guestDid: guestDid)) return;
    }

    final refresh = _fetchEncryptionKey(guestDid: guestDid);
    _encKeyRefresh = refresh;
    try {
      await refresh;
    } finally {
      if (identical(_encKeyRefresh, refresh)) _encKeyRefresh = null;
    }
  }

  static Future<void> _fetchEncryptionKey({String? guestDid}) async {
    // 加密描述符是按设备签发的：这里、签名 query、请求 Cookie 三处必须同一个
    // did，否则斗鱼边车会直接 403（且不带 API 错误码，很难排查）。
    final did = guestDid ?? effectiveDeviceId();
    final response = await HttpClient.instance.getJson(
      _apiDouyuEnc,
      queryParameters: {'did': did},
      header: requestHeaders('', guestDid),
    );
    final rawData = response is Map ? response['data'] : null;
    if (rawData is! Map) {
      throw const FormatException('Douyu encryption response is missing data');
    }
    final data = Map<String, dynamic>.from(rawData);
    if (!isEncryptionKeyUsable(data, nowSeconds: _nowSeconds())) {
      throw const FormatException('Douyu encryption descriptor is incomplete or expired');
    }
    _encKey = data;
    _encKeyFetchedAtSeconds = _nowSeconds();
    _encKeyDeviceId = did;
  }

  /// Creates the browser DID used by a single app process.
  static String generateDeviceId({Random? random}) {
    final source = random ?? Random.secure();
    return List<String>.generate(32, (_) => source.nextInt(16).toRadixString(16)).join();
  }

  static Map<String, String> requestHeaders([String roomId = '', String? guestDid]) {
    final referer = roomId.isEmpty ? 'https://www.douyu.com/' : 'https://www.douyu.com/$roomId';
    return <String, String>{
      'accept': 'application/json, text/plain, */*',
      'accept-language': 'zh-CN,zh;q=0.9,en;q=0.7',
      'origin': 'https://www.douyu.com',
      'referer': referer,
      'user-agent': userAgent,
      'cookie': guestDid != null ? anonymousCookieHeader(guestDid) : cookieHeader(),
    };
  }

  /// 游客兜底的请求 Cookie：只带设备号，账号会话字段一个都不带。
  /// 登录态失效（令牌被吊销）时，斗鱼会把带旧令牌的请求当成「无效登录」，
  /// 反而比纯游客更容易被拒；兜底时索性换成全新身份。
  static String anonymousCookieHeader(String guestDid) => 'dy_did=$guestDid; acf_did=$guestDid';

  /// 兜底用的游客设备号：每次重试都换新，避免沿用被服务端限流的旧身份。
  static String newGuestDeviceId() => generateDeviceId();

  /// Keep the signer DID consistent with its request Cookie, while appending
  /// optional account session fields to Douyu request/playback headers.
  static String cookieHeader({String? accountCookie}) {
    // 不显式传 cookie 时只带「还能当登录用」的那份；失效的一律降级为纯游客。
    final stored = accountCookie ?? usableAccountCookie();
    final normalized = normalizeAccountCookie(stored).replaceFirst(RegExp(r'^Cookie:\s*', caseSensitive: false), '');
    // did 与签名保持一致：账号 cookie 自带 dy_did 时沿用它，不覆盖
    final did = effectiveDeviceId(accountCookie: normalized);
    final fields = <String>['dy_did=$did', 'acf_did=$did'];
    for (final piece in normalized.split(';')) {
      final separator = piece.indexOf('=');
      if (separator <= 0) continue;
      final name = piece.substring(0, separator).trim();
      if (!RegExp(r"^[A-Za-z0-9_!#$%&'*+.^`|~-]+$").hasMatch(name)) continue;
      if (name.toLowerCase() == 'dy_did' || name.toLowerCase() == 'acf_did') continue;
      // LTP0 属于 passport.douyu.com（续期密钥，不是会话字段），
      // 发给取流接口既没必要，也容易让边车直接 403。
      if (name.toLowerCase() == longTermTokenName.toLowerCase()) continue;
      fields.add('$name=${piece.substring(separator + 1).trim()}');
    }
    return fields.join('; ');
  }

  static String _configuredAccountCookie() {
    try {
      return SettingsService.to.cookieManager.douyuCookie.value;
    } catch (_) {
      return '';
    }
  }

  /// 真正能当登录用的账号 cookie。
  ///
  /// 斗鱼对「带着已失效令牌」的请求比对纯游客还严格：边车直接 403，
  /// 而且取加密描述符那一步抛的是 FormatException / DioException，
  /// 并不走 `DouyuPlayApiException` 通道——上层兜底根本接不到，
  /// 表现就是电视端「读取视频信息失败 · 请先登录」。
  ///
  /// 所以这里把「没有会话令牌」和「已过期且无法续期」两种状态一律降级为
  /// 纯游客（只带设备号），与手机/平板未登录时的行为完全一致。
  static String usableAccountCookie() {
    final stored = normalizeAccountCookie(_configuredAccountCookie());
    if (stored.isEmpty) return '';
    final state = sessionState(stored);
    return state == DouyuSessionState.valid || state == DouyuSessionState.expiredRefreshable ? stored : '';
  }

  /// 当前是否持有可用登录态（站点层据此决定是否直接走游客链路）。
  static bool get hasUsableAccountSession => usableAccountCookie().isNotEmpty;

  static Map<String, String> playbackHeaders(String roomId, [String? guestDid]) => <String, String>{
    'origin': 'https://www.douyu.com',
    'referer': 'https://www.douyu.com/$roomId',
    'user-agent': userAgent,
    'cookie': guestDid != null ? anonymousCookieHeader(guestDid) : cookieHeader(),
  };

  /// Builds the form body from an already validated encryption descriptor.
  /// Exposed as a deterministic unit-test seam for the platform signing path.
  static String buildSignedData({
    required Map<String, dynamic> encryptionKey,
    required String roomId,
    required int timestampSeconds,
    int rate = -1,
    String cdn = '',
    String deviceId = defaultDeviceId,
  }) {
    if (!isEncryptionKeyUsable(encryptionKey, nowSeconds: timestampSeconds, safetySeconds: 0)) {
      throw const FormatException('Douyu encryption descriptor is incomplete or expired');
    }
    final key = encryptionKey['key'].toString();
    final randStr = encryptionKey['rand_str'].toString();
    final encTime = _asInt(encryptionKey['enc_time'])!;
    final salt = _asInt(encryptionKey['is_special']) == 1 ? '' : '$roomId$timestampSeconds';

    var secret = randStr;
    for (var index = 0; index < encTime; index++) {
      secret = md5.convert(utf8.encode('$secret$key')).toString();
    }
    final auth = md5.convert(utf8.encode('$secret$key$salt')).toString();
    return Uri(
      queryParameters: <String, String>{
        'enc_data': encryptionKey['enc_data'].toString(),
        'tt': timestampSeconds.toString(),
        'did': deviceId,
        'auth': auth,
        'cdn': cdn,
        'rate': rate.toString(),
        'hevc': '0',
        'fa': '0',
        'ive': '0',
        'ver': 'Douyu_new',
        'iar': '0',
      },
    ).query;
  }

  static Future<String> sign(
    String roomId, {
    int rate = -1,
    String cdn = '',
    bool forceRefresh = false,
    String? guestDid,
  }) async {
    // guestDid 非空 = 游客兜底：完全不带账号会话字段，用独立设备号签名。
    // 三处（Cookie / 签名 did / 加密描述符 did）都用同一个游客 did。
    final did = guestDid ?? effectiveDeviceId();
    await _encKeyUpdate(forceRefresh: forceRefresh, guestDid: guestDid);
    return buildSignedData(
      encryptionKey: _encKey,
      roomId: roomId,
      timestampSeconds: _nowSeconds(),
      rate: rate,
      cdn: cdn,
      deviceId: did,
    );
  }

  // ---------------------------------------------------------------------------
  // 账号会话：登录态判定 / 设备号对齐 / LTP0 自动续期
  // （移植自上游 pure_live 的 DouyuUtils，适配本项目的设置存储）
  // ---------------------------------------------------------------------------

  /// 网页版 `dy_auth` 的有效期。斗鱼发 7 天，这个值存在浏览器 Set-Cookie 属性里，
  /// 粘贴出来的字符串读不到，只能靠「保存时间 + 7 天」推算。
  static const Duration webCookieLifetime = Duration(days: 7);

  /// 提前一天续期：多一次请求，换播放中不会撞到过期。
  static const Duration refreshMargin = Duration(days: 1);

  static const String jwtTokenName = 'acf_jwt_token';
  static const String authTokenName = 'acf_auth';
  static const String webAuthTokenName = 'dy_auth';
  static const String longTermTokenName = 'LTP0';
  static const String deviceIdName = 'dy_did';

  /// 续期用的 passport 接口：只要 LTP0 + dy_did 就能换新 token，无需重新扫码。
  static const String _apiDouyuPassport = 'https://passport.douyu.com/lapi/passport/iframe/safeAuth';

  /// `Set-Cookie` 里长得和字段一样的属性，写回 Cookie 头会污染请求。
  static const Set<String> _setCookieAttributes = <String>{
    'path',
    'domain',
    'expires',
    'max-age',
    'samesite',
    'secure',
    'httponly',
  };

  /// 加密描述符是按设备签发的，切换账号（dy_did 变了）必须重新取。
  static String? _encKeyDeviceId;

  static List<({String name, String value})> parseCookieFields(String cookie) {
    final fields = <({String name, String value})>[];
    for (final piece in cookie.split(';')) {
      final separator = piece.indexOf('=');
      if (separator <= 0) continue;
      final name = piece.substring(0, separator).trim();
      if (name.isEmpty) continue;
      fields.add((name: name, value: piece.substring(separator + 1).trim()));
    }
    return fields;
  }

  /// 取某个 cookie 字段的值（名字不区分大小写）。
  static String? cookieField(String cookie, String name) {
    final wanted = name.toLowerCase();
    for (final field in parseCookieFields(cookie)) {
      if (field.name.toLowerCase() == wanted) return field.value;
    }
    return null;
  }

  /// 会话令牌：H5 版是 `acf_jwt_token`/`acf_auth`，网页版是 `dy_auth`。
  /// 只读 JWT 会把手动粘贴的网页登录误判成未登录。
  static String? sessionToken(String cookie) =>
      cookieField(cookie, jwtTokenName) ?? cookieField(cookie, authTokenName) ?? cookieField(cookie, webAuthTokenName);

  /// 解 JWT payload；不是 JWT 时返回 null（手工粘贴的 cookie 不该让请求崩）。
  static Map<String, dynamic>? decodeJwtPayload(String token) {
    final parts = token.split('.');
    if (parts.length != 3) return null;
    try {
      var payload = parts[1].replaceAll('-', '+').replaceAll('_', '/');
      switch (payload.length % 4) {
        case 2:
          payload += '==';
        case 3:
          payload += '=';
      }
      final decoded = jsonDecode(utf8.decode(base64.decode(payload)));
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } catch (_) {
      return null;
    }
  }

  /// 会话到期时间：JWT 的 exp 优先；网页版 dy_auth 读不到，用保存时间 + 7 天。
  static DateTime? sessionExpiry(String cookie, {DateTime? now, DateTime? savedAt}) {
    final token = sessionToken(cookie);
    if (token == null || token.isEmpty) return null;

    final expiresAt = _asInt(decodeJwtPayload(token)?['exp']);
    if (expiresAt != null && expiresAt > 0) {
      return DateTime.fromMillisecondsSinceEpoch(expiresAt * 1000);
    }
    return savedAt?.add(webCookieLifetime);
  }

  /// cookie 是否已经不能当登录用（没有令牌一律算过期：那就是游客请求）。
  static bool isSessionExpired(String cookie, {DateTime? now, DateTime? savedAt}) {
    if (sessionToken(cookie) == null) return true;
    final expiry = sessionExpiry(cookie, now: now, savedAt: savedAt ?? storedSessionSavedAt());
    return expiry != null && !expiry.isAfter(now ?? DateTime.now());
  }

  /// 是否已经到了该续期的时间点（到期前 [refreshMargin] 内）。
  static bool shouldRefreshSession(String cookie, {DateTime? now, DateTime? savedAt}) {
    if (sessionToken(cookie) == null) return true;
    final expiry = sessionExpiry(cookie, now: now, savedAt: savedAt ?? storedSessionSavedAt());
    if (expiry == null) return false;
    return !(now ?? DateTime.now()).isBefore(expiry.subtract(refreshMargin));
  }

  /// 续期需要的两样东西：LTP0 与登录设备号。
  /// cookie 里带、账号页单独填、上次存下来的，三者任一都算。
  static ({String? longTerm, String? did}) refreshCredentials(String cookie, {String? longTerm, String? did}) {
    final resolvedLongTerm = _nonBlank(longTerm) ?? _nonBlank(cookieField(cookie, longTermTokenName)) ?? _storedLtp0();
    // 这里不能回退到进程随机 did：续期必须使用登录签发时的设备号，
    // 现编一个只会让 passport 直接拒绝。
    final resolvedDid = _nonBlank(did) ?? _nonBlank(cookieField(cookie, deviceIdName)) ?? _storedDid();
    return (longTerm: resolvedLongTerm, did: resolvedDid);
  }

  static bool canRefreshSession(String cookie, {String? longTerm, String? did}) {
    final credentials = refreshCredentials(cookie, longTerm: longTerm, did: did);
    return credentials.longTerm != null && credentials.did != null;
  }

  /// 账号页展示用的登录态。
  static DouyuSessionState sessionState(String cookie, {DateTime? now, DateTime? savedAt}) {
    final normalized = normalizeAccountCookie(cookie);
    if (normalized.isEmpty) return DouyuSessionState.none;

    final at = now ?? DateTime.now();
    final expiry = sessionExpiry(normalized, now: at, savedAt: savedAt ?? storedSessionSavedAt());
    // 读不到 expiry 的令牌（网页版 dy_auth）是「有效但不知道何时结束」，
    // 不能当成游客，也不能当成过期。
    if (sessionToken(normalized) == null) return DouyuSessionState.guest;
    if (expiry == null || expiry.isAfter(at)) return DouyuSessionState.valid;
    return canRefreshSession(normalized) ? DouyuSessionState.expiredRefreshable : DouyuSessionState.expired;
  }

  /// 签名与 Cookie 头必须用同一个设备号。
  ///
  /// 账号 cookie 自带 `dy_did` 时优先用它——用别的设备号签名，斗鱼会把有效登录
  /// 当成游客（表现就是「登录了却只有蓝光4M」）。进程随机 did 只作兜底。
  static String effectiveDeviceId({String? accountCookie}) {
    final stored = accountCookie ?? usableAccountCookie();
    final did = cookieField(stored, deviceIdName);
    return did != null && did.isNotEmpty ? did : deviceId;
  }

  /// 把响应里的 `Set-Cookie` 合并进 cookie，保留响应没提到的字段。
  ///
  /// 直接拿响应字段覆盖整条 cookie 会丢掉 LTP0，续期就只能成功一次。
  static String mergeSetCookieLines(String cookie, Iterable<String> setCookieLines) {
    final fields = <String, String>{for (final field in parseCookieFields(cookie)) field.name: field.value};

    for (final line in setCookieLines) {
      final pair = line.split(';').first.trim();
      final separator = pair.indexOf('=');
      if (separator <= 0) continue;
      final name = pair.substring(0, separator).trim();
      final value = pair.substring(separator + 1).trim();
      if (name.isEmpty) continue;
      if (_setCookieAttributes.contains(name.toLowerCase())) continue;
      if (value.isEmpty) {
        // 空值＝斗鱼在清这个字段，保留旧值等于复活一个已被吊销的令牌
        fields.remove(name);
        continue;
      }
      fields[name] = value;
    }

    return fields.entries.map((entry) => '${entry.key}=${entry.value}').join('; ');
  }

  /// 续期允许访问的 host 白名单。
  ///
  /// LTP0 是长期凭据（能直接换出新的登录令牌），绝不能跟着重定向发到别处。
  /// 原实现让 Dio 自动跟随重定向且不校验目标，等于把长期凭据交给任何
  /// 能影响 Location 的一方。
  static const Set<String> _renewalHosts = <String>{
    'passport.douyu.com',
    'www.douyu.com',
    'm.douyu.com',
    'douyu.com',
  };

  static const Set<int> _renewalRedirectStatus = <int>{301, 302, 303, 307, 308};

  /// 手动逐跳上限：正常续期一跳就结束，留几跳余量即可。
  static const int _maxRenewalHops = 6;

  /// 续期链路上只携带的长期 cookie；必须跟踪服务端是否撤销了它们。
  static const Set<String> _longTermCookieNames = <String>{longTermTokenName, deviceIdName};

  /// cookie 值里不允许出现的字符（控制符、分隔符、非 ASCII）。
  static final RegExp _invalidCookieValue = RegExp(r'[\x00-\x20\x7f-\uffff",;\\]');

  /// 续期过程中下发的单个 cookie，带作用域与有效期，用于逐跳决定是否回发。
  ///
  /// 顶层私有类：Dart 不支持类内嵌套类声明。
  /// 解析单行 Set-Cookie；只关心长期 cookie，其余原样交由 mergeSetCookieLines。

  /// 用 LTP0 续期，返回续期后的 cookie；无法续期/服务端没给新 cookie 时返回 null。
  static Future<String?> refreshSession({
    String? accountCookie,
    DateTime? savedAt,
    bool force = false,
    String? longTerm,
    String? did,
  }) async {
    final stored = normalizeAccountCookie(accountCookie ?? _configuredAccountCookie());
    if (stored.isEmpty) return null;

    final credentials = refreshCredentials(stored, longTerm: longTerm, did: did);
    if (credentials.longTerm == null || credentials.did == null) return null;
    if (!force && !shouldRefreshSession(stored, savedAt: savedAt)) return null;

    final resolvedDid = credentials.did!;
    final resolvedLongTerm = credentials.longTerm!;
    // 凭据本身带非法字符时直接放弃：拼进 Cookie 头会注入额外字段。
    if (_invalidCookieValue.hasMatch(resolvedDid) || _invalidCookieValue.hasMatch(resolvedLongTerm)) {
      CoreLog.w('斗鱼登录续期放弃：长期凭据格式非法');
      return null;
    }

    final milliseconds = DateTime.now().millisecondsSinceEpoch.toString();
    final url = Uri.parse(_apiDouyuPassport).replace(
      queryParameters: <String, String>{
        'client_id': '1',
        't': milliseconds,
        '_': milliseconds,
        'callback': 'axiosJsonpCallback',
      },
    );

    // 账号一致性基线：续期回来的必须是同一个账号，否则宁可退回游客。
    final expectedUid = accountUid(stored);

    // 这个请求就是 LTP0 存在的意义：没有它 passport 只会当游客处理。
    final List<String> setCookies;
    try {
      setCookies = await _fetchSetCookies(url, <String, String>{
        ...requestHeaders(),
        'cookie': '$deviceIdName=$resolvedDid;$longTermTokenName=$resolvedLongTerm',
      }, initialLongTerm: <String, String>{
        deviceIdName: resolvedDid,
        longTermTokenName: resolvedLongTerm,
      });
    } catch (error) {
      // 原始异常可能带着票据（跳转地址、请求头、响应体），只记类型不外泄内容。
      CoreLog.w('斗鱼登录续期失败: ${error.runtimeType}');
      return null;
    }

    // 没有任何 Set-Cookie = 服务端没续期。这里必须保持无操作：
    // 记录一个续期时间会让快死的 cookie 又「看起来新鲜」七天。
    if (setCookies.isEmpty) return null;

    final renewed = mergeSetCookieLines(stored, setCookies);
    if (renewed.isEmpty) return null;
    if (sessionToken(renewed) == null) return null;

    // 账号一致性：服务端明确撤销了长期凭据时，合并结果里已经没有 LTP0，
    // 这属于正常下线，不算串号；其余情况必须同账号。
    final renewedUid = accountUid(renewed);
    if (expectedUid != null && renewedUid != null && expectedUid != renewedUid) {
      CoreLog.w('斗鱼登录续期放弃：返回的账号与本地不一致');
      return null;
    }

    await _persistCookie(renewed, DateTime.now());
    return renewed;
  }

  /// 账号 uid：优先读 `acf_uid`，退而读会话令牌 JWT 里的 uid。
  /// 读不到返回 null——调用方据此跳过一致性校验，不误伤手工粘贴的 cookie。
  static String? accountUid(String cookie) {
    final direct = _nonBlank(cookieField(cookie, 'acf_uid'));
    if (direct != null) return direct;
    final token = sessionToken(cookie);
    if (token == null) return null;
    final payload = decodeJwtPayload(token);
    if (payload == null) return null;
    return _nonBlank(payload['uid']?.toString()) ?? _nonBlank(payload['acf_uid']?.toString());
  }

  /// 需要时静默续期。永不抛出：续期失败最多是退回游客请求，比播放直接失败好。
  static Future<void> ensureFreshSession({
    String? accountCookie,
    DateTime? savedAt,
    bool force = false,
    String? longTerm,
    String? did,
  }) async {
    try {
      final stored = normalizeAccountCookie(accountCookie ?? _configuredAccountCookie());
      if (stored.isEmpty || !canRefreshSession(stored, longTerm: longTerm, did: did)) return;
      // force 是失败路径：请求已经被当成游客了，比任何时间戳都更能说明问题
      if (!force && !shouldRefreshSession(stored, savedAt: savedAt)) return;
      await refreshSession(accountCookie: stored, savedAt: savedAt, force: force, longTerm: longTerm, did: did);
    } catch (error) {
      // 只记异常类型：原始 DioException 的 toString() 会带上跳转地址与请求头。
      CoreLog.w('斗鱼登录续期失败: ${error.runtimeType}');
    }
  }

  /// 手动逐跳取 Set-Cookie。
  ///
  /// 不让 Dio 自动跟随重定向：自动跟随会把 LTP0 原样发到 Location 指向的
  /// 任意域。每跳都重新校验 scheme/host/端口/authority，并跟踪服务端对长期
  /// cookie 的撤销（空值或已过期），撤销后不再回发。
  static Future<List<String>> _fetchSetCookies(
    Uri url,
    Map<String, String> headers, {
    required Map<String, String> initialLongTerm,
  }) async {
    final collected = <String>[];
    final issued = <String, _IssuedCookie>{};
    final revoked = <String>{};
    var uri = url;

    for (var hop = 0; hop < _maxRenewalHops; hop++) {
      if (uri.scheme != 'https' ||
          !_renewalHosts.contains(uri.host) ||
          uri.authority.contains('@') ||
          uri.port != 443) {
        throw const FormatException('Douyu renewal returned an invalid redirect target');
      }

      final now = DateTime.now();
      final cookieParts = <String>[];
      for (final name in _longTermCookieNames) {
        if (revoked.contains(name)) continue;
        final replacement = issued[name];
        if (replacement == null) {
          final initial = initialLongTerm[name];
          if (initial != null) cookieParts.add('$name=$initial');
        } else if (replacement.matches(uri, now)) {
          cookieParts.add('$name=${replacement.value}');
        }
      }

      final response = await HttpClient.instance.dio.get<dynamic>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.plain,
          headers: <String, String>{...headers, 'cookie': cookieParts.join('; ')},
          followRedirects: false,
          validateStatus: (status) =>
              status != null && ((status >= 200 && status < 300) || _renewalRedirectStatus.contains(status)),
        ),
      );

      final receivedAt = DateTime.now();
      for (final raw in response.headers['set-cookie'] ?? const <String>[]) {
        collected.add(raw);
        final parsed = _parseSetCookie(raw, uri, receivedAt);
        if (parsed == null) continue;
        if (parsed.revoked) {
          issued.remove(parsed.name);
          revoked.add(parsed.name);
        } else {
          issued[parsed.name] = parsed.cookie!;
          revoked.remove(parsed.name);
        }
      }

      if (!_renewalRedirectStatus.contains(response.statusCode)) return collected;

      final location = response.headers.value('location');
      if (location == null || location.trim().isEmpty) return collected;
      uri = uri.resolve(location.trim()).removeFragment();
    }

    throw const FormatException('Douyu renewal exceeded the redirect limit');
  }

  /// 解析单行 Set-Cookie；只关心长期 cookie，其余原样交由 mergeSetCookieLines。
  static ({String name, _IssuedCookie? cookie, bool revoked})? _parseSetCookie(
    String raw,
    Uri uri,
    DateTime receivedAt,
  ) {
    final segments = raw.split(';');
    final pair = segments.first.trim();
    final separator = pair.indexOf('=');
    if (separator <= 0) return null;
    final name = pair.substring(0, separator).trim();
    if (name.isEmpty) return null;
    final value = pair.substring(separator + 1).trim();
    // 只对长期 cookie 做作用域/有效期跟踪；其它字段的语义不变。
    if (!_longTermCookieNames.contains(name)) return null;

    String? domain;
    String? path;
    int? maxAge;
    DateTime? expires;
    for (final segment in segments.skip(1)) {
      final index = segment.indexOf('=');
      final key = (index < 0 ? segment : segment.substring(0, index)).trim().toLowerCase();
      final attribute = index < 0 ? '' : segment.substring(index + 1).trim();
      switch (key) {
        case 'domain':
          domain = attribute.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
        case 'path':
          path = attribute;
        case 'max-age':
          maxAge = int.tryParse(attribute);
        case 'expires':
          expires = _parseHttpDate(attribute);
      }
    }

    // domain 必须仍在 douyu.com 族内，且与当前请求 host 匹配。
    if (domain != null && domain.isNotEmpty) {
      final inFamily = domain == 'douyu.com' || domain.endsWith('.douyu.com');
      final matchesHost = uri.host == domain || uri.host.endsWith('.$domain');
      if (!inFamily || !matchesHost) return null;
    }

    final expiry = maxAge == null ? expires : receivedAt.add(Duration(seconds: maxAge));
    // 空值 / 已过期 = 服务端在撤销这个长期 cookie。
    if (value.isEmpty || value == '""' || expiry?.isAfter(receivedAt) == false) {
      return (name: name, cookie: null, revoked: true);
    }
    if (_invalidCookieValue.hasMatch(value)) {
      throw const FormatException('Douyu renewal returned an invalid cookie value');
    }

    final requestPath = uri.path;
    final lastSlash = requestPath.lastIndexOf('/');
    return (
      name: name,
      cookie: _IssuedCookie(
        name: name,
        value: value,
        domain: domain ?? uri.host,
        path: path != null && path.startsWith('/')
            ? path
            : (lastSlash <= 0 ? '/' : requestPath.substring(0, lastSlash)),
        hostOnly: domain == null,
        expires: expiry,
      ),
      revoked: false,
    );
  }

  /// 解析 HTTP 日期（RFC 1123 / RFC 850 / asctime）。
  ///
  /// 不引入 `dart:io` 的 HttpDate：本文件在 Web 目标上也要能编译。
  static DateTime? _parseHttpDate(String value) {
    final text = value.trim();
    if (text.isEmpty) return null;
    final iso = DateTime.tryParse(text);
    if (iso != null) return iso.toUtc();

    const months = <String, int>{
      'jan': 1,
      'feb': 2,
      'mar': 3,
      'apr': 4,
      'may': 5,
      'jun': 6,
      'jul': 7,
      'aug': 8,
      'sep': 9,
      'oct': 10,
      'nov': 11,
      'dec': 12,
    };
    // "Wed, 21 Oct 2015 07:28:00 GMT" 与 "Wednesday, 21-Oct-15 07:28:00 GMT"
    final match = RegExp(
      r'^(?:[A-Za-z]+,?\s+)?(\d{1,2})[-\s]([A-Za-z]{3})[A-Za-z]*[-\s](\d{2,4})\s+(\d{1,2}):(\d{2}):(\d{2})',
    ).firstMatch(text);
    if (match == null) return null;
    final month = months[match.group(2)!.toLowerCase()];
    if (month == null) return null;
    var year = int.parse(match.group(3)!);
    if (year < 100) year += year < 70 ? 2000 : 1900;
    return DateTime.utc(
      year,
      month,
      int.parse(match.group(1)!),
      int.parse(match.group(4)!),
      int.parse(match.group(5)!),
      int.parse(match.group(6)!),
    );
  }

  static Future<void> _persistCookie(String cookie, DateTime savedAt) async {
    try {
      final cookies = SettingsService.to.cookieManager;
      cookies.douyuCookie.value = cookie;
      // 记住保存时间，否则网页版的七天规则没有起点
      cookies.douyuCookieSavedAt.value = savedAt.millisecondsSinceEpoch ~/ 1000;
      // 续期后的令牌也推给 NAS（常连同步），避免两端登录态不一致
      cookies.notifyLoginChanged();
    } catch (_) {
      // 设置不可用（测试/无头环境）：续期结果仍返回给调用方，本次请求照样受益
    }
  }

  /// 记录 cookie 的保存时间（秒）；没记录过返回 null，界面显示「未知」而不是编一个。
  static DateTime? storedSessionSavedAt({int? savedAtSeconds}) {
    try {
      final seconds = savedAtSeconds ?? SettingsService.to.cookieManager.douyuCookieSavedAt.value;
      return seconds > 0 ? DateTime.fromMillisecondsSinceEpoch(seconds * 1000) : null;
    } catch (_) {
      return null;
    }
  }

  /// 账号昵称：登录 cookie 里直接带着（URL 编码），不需要额外请求。
  static String accountNick(String cookie) {
    final raw = cookieField(cookie, 'acf_nickname') ?? cookieField(cookie, 'acf_username') ?? '';
    if (raw.isEmpty) return '';
    try {
      return Uri.decodeComponent(raw);
    } catch (_) {
      return raw;
    }
  }

  static String? _nonBlank(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  static String? _storedLtp0() {
    try {
      return _nonBlank(SettingsService.to.cookieManager.douyuLtp0.value);
    } catch (_) {
      return null;
    }
  }

  static String? _storedDid() {
    try {
      return _nonBlank(SettingsService.to.cookieManager.douyuDid.value);
    } catch (_) {
      return null;
    }
  }

  static int? _asInt(dynamic value) {
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString() ?? '');
  }

  static bool _nonEmpty(dynamic value) => value?.toString().trim().isNotEmpty == true;
}
