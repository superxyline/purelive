import 'package:dio/dio.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/core/utils/douyin/douyin_request_params.dart';

/// 抖音游客凭证（ttwid）。
///
/// 未登录时所有抖音接口都靠它标识游客身份。此前只靠请求 live.douyin.com 页面、
/// 从 Set-Cookie 里捡 ttwid——页面一旦改版或撞上风控页就拿不到。这里优先走
/// 字节的 ttwid 注册接口（纯 JSON，不依赖页面结构），失败再回退 HEAD 直播首页
/// （做法参照 sunset-L/dart_simple_live_fork）。
class DouyinGuestTtwid {
  DouyinGuestTtwid._();

  /// 拿到的凭证缓存 6 小时；拿不到时 1 分钟内不再重试，避免接口抖动时请求风暴。
  static const Duration _cacheDuration = Duration(hours: 6);
  static const Duration _failureCacheDuration = Duration(minutes: 1);

  static const String _registerUrl = "https://ttwid.bytedance.com/ttwid/union/register/";

  static const Map<String, dynamic> _registerBody = {
    "aid": 6383,
    "union": true,
    "needFid": false,
    "region": "cn",
    "cbUrlProtocol": "https",
    "service": "live.douyin.com",
  };

  static String? _cached;
  static DateTime? _fetchedAt;
  static Future<String?>? _request;
  // 代数号：[invalidate] 之后，在途的旧请求不能把结果写回已清空的缓存。
  static int _generation = 0;

  /// 取游客 ttwid（形如 `ttwid=...`，拿不到为 null）。
  /// 缓存新鲜直接返回，否则发请求；在途请求合并。
  static Future<String?> get({bool forceRefresh = false}) {
    final fetchedAt = _fetchedAt;
    if (!forceRefresh && fetchedAt != null) {
      final duration = _cached == null ? _failureCacheDuration : _cacheDuration;
      if (DateTime.now().difference(fetchedAt) < duration) return Future.value(_cached);
    }

    final pending = _request;
    if (pending != null) return pending;

    final generation = _generation;
    late final Future<String?> request;
    request = _fetch().then((ttwid) {
      if (generation == _generation) {
        _cached = ttwid;
        _fetchedAt = DateTime.now();
      }
      return ttwid;
    }).whenComplete(() {
      if (identical(_request, request)) _request = null;
    });
    _request = request;
    return request;
  }

  /// 作废缓存（凭证疑似失效时调用），下一次 [get] 会重新获取。
  static void invalidate() {
    _generation++;
    _cached = null;
    _fetchedAt = null;
  }

  /// 从 Set-Cookie 列表里取出 `ttwid=...` 这一段（含名字）。
  static String? parseTtwid(dynamic setCookies) {
    if (setCookies is! Iterable) return null;
    for (final setCookie in setCookies) {
      final pair = setCookie.toString().split(";").first.trim();
      if (pair.toLowerCase().startsWith("ttwid=") && pair.length > 6) return pair;
    }
    return null;
  }

  static Future<String?> _fetch() async {
    // 走共享 Dio 以沿用应用内代理配置；日志拦截器只在出错时打印响应头。
    final dio = HttpClient.instance.dio;
    try {
      final response = await dio.post(
        _registerUrl,
        data: _registerBody,
        options: Options(
          headers: const {"User-Agent": DouyinRequestParams.kDefaultUserAgent},
          contentType: Headers.jsonContentType,
          responseType: ResponseType.plain,
        ),
      );
      final ttwid = parseTtwid(response.headers.map['set-cookie']);
      if (ttwid != null) return ttwid;
    } catch (e) {
      CoreLog.w('douyin guest ttwid register failed: $e');
    }

    try {
      final response = await HttpClient.instance.head(
        'https://live.douyin.com/',
        header: const {"User-Agent": DouyinRequestParams.kDefaultUserAgent},
      );
      return parseTtwid(response.headers.map['set-cookie']);
    } catch (e) {
      CoreLog.w('douyin guest ttwid (live.douyin.com) failed: $e');
      return null;
    }
  }
}
