import 'dart:convert';

import 'package:pure_live/common/index.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:dio/dio.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/core/site/douyin/douyin_search_sign.dart';
import 'package:pure_live/core/site/douyin/douyin_audience.dart';
import 'package:pure_live/core/site/douyin/douyin_guest_ttwid.dart';

class DouyinSearch {
  static const String host = 'https://live.douyin.com';



  static const String _sourceLive = 'live';
  static const String _sourceStream = 'stream';
  static const String _sourcePartition = 'partition';
  static const String userAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  /// 搜索接口专用 UA：必须与 a_bogus 签名里的浏览器指纹参数（Chrome 116 /
  /// version_code 190500）配套。换成别的 UA 服务端会判「指纹不一致」，
  /// 照样返回 status 0 + 空 data 的 verify_check。
  static const String searchUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/116.0.5845.97 Safari/537.36 '
      'Core/1.116.567.400 QQBrowser/19.7.6764.400';

  static const Map<String, dynamic> defaultHeaders = {
    'User-Agent': userAgent,
    'Accept': 'application/json, text/plain, */*',
    'Accept-Language': 'zh-CN,zh;q=0.9',
  };

  static String _cookie = '';
  static Future<String>? _cookieRequest;
  static String _configuredCookieSnapshot = '';
  /// 每个关键字当前这一轮搜索的分页状态（最近 8 个关键字）。
  static final Map<String, _DouyinSearchSession> _sessions = {};
  static bool _cookieIsAnonymous = false;
  static DateTime? _anonymousCookieFetchedAt;
  static const Duration _anonymousCookieTtl = Duration(hours: 6);

  static Future<String> _getCookie() async {
    final configuredCookie = SettingsService.to.cookieManager.douyinCookie.v.trim();

    if (configuredCookie.isNotEmpty) {
      _applyCookie(configuredCookie, anonymous: false);
      return _cookie;
    }

    // A user may clear or replace the account cookie while the process stays
    // alive. Do not keep searching with the old authenticated session.
    if (_configuredCookieSnapshot.isNotEmpty) {
      _applyCookie('', anonymous: false);
    }

    final now = DateTime.now();
    final fetchedAt = _anonymousCookieFetchedAt;
    final anonymousFresh =
        _cookieIsAnonymous && fetchedAt != null && now.difference(fetchedAt) < _anonymousCookieTtl;
    if (_cookie.isNotEmpty && anonymousFresh) return _cookie;

    try {
      final cookie = await (_cookieRequest ??= _fetchCookie());
      _cookieRequest = null;

      if (cookie.isNotEmpty) {
        _applyCookie(cookie, anonymous: true);
      } else if (_cookieIsAnonymous) {
        // 换新失败：旧游客凭证先继续用，到下一次过期检查再试。
        _anonymousCookieFetchedAt = now;
      }

      return _cookie;
    } catch (e) {
      _cookieRequest = null;
      CoreLog.error(e);
      return '';
    }
  }

  /// 写入当前 cookie。值有变化（换号、退出登录、游客凭证轮换）时清空分页会话：
  /// 旧 cookie 下拿到的游标对新会话没有意义。
  static void _applyCookie(String value, {required bool anonymous}) {
    if (anonymous) {
      _configuredCookieSnapshot = '';
    } else {
      _configuredCookieSnapshot = value;
    }
    if (_cookie == value && _cookieIsAnonymous == anonymous) {
      // 游客凭证轮换后拿回了同一个值：也算换新过，重新计时。
      if (anonymous) _anonymousCookieFetchedAt = DateTime.now();
      return;
    }
    _cookie = value;
    _cookieIsAnonymous = anonymous;
    if (anonymous) _anonymousCookieFetchedAt = DateTime.now();
    _sessions.clear();
  }

  /// 取游客 cookie：优先 ttwid 注册接口（不依赖页面结构），失败再从直播首页
  /// 的 Set-Cookie 里收集。
  static Future<String> _fetchCookie() async {
    final ttwid = await DouyinGuestTtwid.get();
    if (ttwid != null && ttwid.isNotEmpty) return ttwid;

    try {
      final response = await HttpClient.instance.get(
        host,
        queryParameters: const {'from_nav': '1'},
        header: defaultHeaders,
      );

      final setCookieValues = response.headers.map['set-cookie'] ?? const <String>[];

      final cookies = <String>[];

      for (final value in setCookieValues) {
        final cookie = value.split(';').first.trim();

        if (cookie.startsWith('ttwid=') || cookie.startsWith('UIFID_TEMP=')) {
          cookies.add(cookie);
        }
      }

      return cookies.join('; ');
    } catch (e) {
      CoreLog.error(e);
      return '';
    }
  }

  static Future<Map<String, dynamic>> _getHeaders(String keyword) async {
    final cookie = await _getCookie();

    return {
      ...defaultHeaders,
      'Referer': 'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?source=switch_tab&type=live',
      'Origin': 'https://www.douyin.com',
      'Sec-Fetch-Dest': 'empty',
      'Sec-Fetch-Mode': 'cors',
      'Sec-Fetch-Site': 'same-origin',
      if (cookie.isNotEmpty) 'Cookie': cookie,
    };
  }

  static String _firstNonEmpty(List<dynamic> values) {
    for (final value in values) {
      if (value == null) continue;

      final text = value.toString();

      if (text.isNotEmpty) {
        return text;
      }
    }

    return '';
  }

  static Map<String, dynamic>? _asMap(dynamic value) {
    if (value is Map<String, dynamic>) {
      return value;
    }

    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }

    return null;
  }

  static dynamic _mapValue(dynamic value, String key) {
    final map = _asMap(value);
    return map?[key];
  }

  static Map<String, dynamic>? _parseRawLiveData(dynamic item) {
    final itemMap = _asMap(item);

    if (itemMap == null) {
      return null;
    }

    final candidates = <dynamic>[
      _mapValue(_mapValue(itemMap, 'lives'), 'rawdata'),
      _mapValue(_mapValue(itemMap, 'lives'), 'raw_data'),
      _mapValue(_mapValue(itemMap, 'live'), 'rawdata'),
      _mapValue(_mapValue(itemMap, 'live_info'), 'rawdata'),
      _mapValue(_mapValue(_mapValue(itemMap, 'aweme_info'), 'live_info'), 'rawdata'),
      _mapValue(_mapValue(itemMap, 'data'), 'rawdata'),
      itemMap['rawdata'],
      itemMap['lives'],
      itemMap['live'],
      itemMap['live_info'],
      _mapValue(_mapValue(itemMap, 'aweme_info'), 'live_info'),
      itemMap['aweme_info'],
      itemMap['data'],
      itemMap,
    ];

    for (final candidate in candidates) {
      if (candidate is String) {
        try {
          final decoded = jsonDecode(candidate);

          if (decoded is Map) {
            return Map<String, dynamic>.from(decoded);
          }
        } catch (_) {}
      } else {
        final map = _asMap(candidate);

        if (map != null) {
          return map;
        }
      }
    }

    return null;
  }

  static LiveRoom? _normalizeSearchItem(Map<String, dynamic>? raw, {Map<String, dynamic>? fallback}) {
    if (raw == null) {
      return null;
    }

    fallback ??= {};

    final room = _asMap(raw['room']) ?? {};
    final owner = _asMap(raw['owner']) ?? {};
    final roomOwner = _asMap(room['owner']) ?? {};

    final roomId = _firstNonEmpty([
      raw['id_str'],
      raw['room_id_str'],
      room['id_str'],
      room['id'],
      raw['room_id'],
      raw['roomId'],
    ]);

    if (roomId.isEmpty) {
      return null;
    }

    final webRid = _firstNonEmpty([owner['web_rid'], raw['web_rid'], roomOwner['web_rid']]);

    final nickname = _firstNonEmpty([owner['nickname'], raw['nickname'], roomOwner['nickname'], fallback['nickname']]);

    final title = _firstNonEmpty([raw['title'], room['title'], fallback['title'], nickname]);

    final cover = _asMap(raw['cover']);
    final roomCover = _asMap(room['cover']);
    final avatarLarge = _asMap(owner['avatar_large']);
    final avatarThumb = _asMap(owner['avatar_thumb']);

    final coverList = roomCover?['url_list'];
    final rawCoverList = cover?['url_list'];
    final avatarList = avatarLarge?['url_list'];
    final avatarThumbList = avatarThumb?['url_list'];

    String getFirstUrl(dynamic value) {
      if (value is List && value.isNotEmpty) {
        return value.first?.toString() ?? '';
      }

      return '';
    }

    final pic = _firstNonEmpty([
      getFirstUrl(avatarList),
      getFirstUrl(rawCoverList),
      getFirstUrl(coverList),
      raw['cover_url'],
    ]);

    final roomOnline = douyinOnlineViewers(room);
    final onlineViewers = roomOnline.isNotEmpty ? roomOnline : douyinOnlineViewers(raw);
    final roomTotal = douyinTotalViewers(room);
    final totalViewers = roomTotal.isNotEmpty ? roomTotal : douyinTotalViewers(raw);
    final nativeAudience = totalViewers.isNotEmpty ? totalViewers : onlineViewers;

    String? tagText;

    final partitionRoadMap = room['partition_road_map'];

    if (partitionRoadMap is List && partitionRoadMap.isNotEmpty) {
      final firstPartition = _asMap(partitionRoadMap.first);

      tagText = firstPartition?['title']?.toString();
    }

    tagText = _firstNonEmpty([raw['video_feed_tag'], tagText, _mapValue(raw['partition'], 'title'), fallback['tag']]);

    final status =
        (raw['status'] is num ? (raw['status'] as num).toInt() : int.tryParse(raw['status']?.toString() ?? '') ?? 0) ==
        2;

    // Keep a deterministic identity. A millisecond timestamp produced invalid
    // room links, changed between refreshes and could collide for adjacent
    // results. The internal room id is a stable fallback when web_rid is absent.
    final realWebRid = webRid.isNotEmpty ? webRid : roomId;

    final avatar = _firstNonEmpty([getFirstUrl(avatarThumbList), getFirstUrl(avatarList)]);

    return LiveRoom(
      roomId: realWebRid,
      title: title,
      cover: pic,
      nick: nickname.isNotEmpty ? nickname : '抖音直播',
      avatar: avatar,
      platform: Sites.douyinSite,
      area: tagText,
      status: status,
      liveStatus: status ? LiveStatus.live : LiveStatus.offline,
      watching: nativeAudience,
      totalViewers: totalViewers,
      onlineViewers: onlineViewers,
      audienceMetricType: totalViewers.isNotEmpty ? AudienceMetricType.totalViewers : AudienceMetricType.onlineViewers,
      link: 'https://live.douyin.com/$realWebRid',
    );
  }

  static List<LiveRoom> _extractSearchVideos(dynamic payload) {
    if (payload is! List) {
      return [];
    }

    final result = <LiveRoom>[];
    final seen = <String>{};

    for (final item in payload) {
      final raw = _parseRawLiveData(item);

      final itemMap = _asMap(item) ?? {};

      final room = _normalizeSearchItem(
        raw,
        fallback: {
          'nickname': itemMap['nickname'],
          'title': itemMap['title'] ?? itemMap['desc'],
          'tag': itemMap['search_keyword'],
        },
      );

      if (room == null) {
        continue;
      }

      if (seen.contains(room.roomId)) {
        continue;
      }

      seen.add(room.roomId!);
      result.add(room);
    }

    return result;
  }

  @visibleForTesting
  static List<LiveRoom> parseSearchPayloadForTesting(dynamic payload) => _extractSearchVideos(payload);

  /// 抖音搜索接口（尤其 general/search/stream）返回 chunked 编码的原始
  /// 响应（十六进制长度行 + JSON 文档流），直接 jsonDecode 会失败。
  /// 非 chunked 响应按单个 JSON 文档处理。
  static List<String> _decodeHttpChunks(String body) {
    if (!RegExp(r'^[0-9a-fA-F]+\r?\n').hasMatch(body)) return [body];
    final bytes = utf8.encode(body);
    final documents = <String>[];
    var position = 0;
    while (position < bytes.length) {
      final end = bytes.indexOf(0x0A, position);
      if (end < 0) break;
      final size = int.tryParse(latin1.decode(bytes.sublist(position, end)).trim().split(';').first, radix: 16);
      if (size == null) break;
      if (size == 0) break;
      final start = end + 1;
      if (start + size > bytes.length) break;
      documents.add(utf8.decode(bytes.sublist(start, start + size), allowMalformed: true));
      position = start + size;
      if (position < bytes.length && bytes[position] == 0x0D) position++;
      if (position < bytes.length && bytes[position] == 0x0A) position++;
    }
    return documents;
  }

  /// 逐文档解析并聚合搜索结果：每个文档取 data 数组交 _extractSearchVideos；
  /// 分页信息（cursor / has_more / search_id）取最后一个带游标的文档。
  /// 流式接口一次响应里有多个文档，只有末尾那个带完整分页信息。
  static _SearchPage _parseDocuments(List<String> documents) {
    final items = <dynamic>[];
    int? cursor;
    bool? hasMore;
    var searchId = '';
    var statusCode = 0;
    var statusMessage = '';
    var verifyCheck = false;

    for (final doc in documents) {
      dynamic decoded;
      try {
        decoded = jsonDecode(doc);
      } catch (_) {
        continue;
      }
      final map = _asMap(decoded);
      if (map == null) continue;

      final data = map['data'];
      if (data is List) items.addAll(data);

      // 业务状态码：搜索被登录校验拦下时 data 为空、只有 status_code/status_msg。
      final rawStatus = map['status_code'] ?? map['statusCode'];
      final docStatus = rawStatus is num ? rawStatus.toInt() : int.tryParse('${rawStatus ?? ''}');
      if (docStatus != null && docStatus != 0) {
        statusCode = docStatus;
        final msg = map['status_msg'] ?? map['statusMsg'];
        if (msg != null) statusMessage = msg.toString();
      }

      final nilInfo = _asMap(map['search_nil_info']);
      final nilType = nilInfo?['search_nil_type']?.toString() ?? '';
      if (nilType == 'verify_check') verifyCheck = true;

      final docCursor = int.tryParse('${map['cursor'] ?? ''}');
      if (docCursor != null || map['has_more'] != null) {
        cursor = docCursor;
        final more = map['has_more'];
        hasMore = more == null ? null : more == true || '$more' == '1';
      }
      final id = _searchIdOf(map['log_pb']);
      if (id.isNotEmpty) searchId = id;
    }

    return _SearchPage(
      rooms: _extractSearchVideos(items),
      rowCount: items.length,
      cursor: cursor,
      hasMore: hasMore,
      searchId: searchId,
      statusCode: statusCode,
      statusMessage: statusMessage,
      verifyCheck: verifyCheck,
    );
  }

  /// search_id = log_pb.impr_id。
  static String _searchIdOf(dynamic logPb) {
    final id = _asMap(logPb)?['impr_id'];
    if (id == null || id == 0 || id == '0') return '';
    return id.toString().trim();
  }

  /// 请求 live 搜索或通用流式搜索的一页。
  ///
  /// [session] 为本轮分页状态：有它时页号大于 1 会带上 search_id；[offset] 由调用方
  /// 给出（有会话用服务端游标，没有则按 pageSize 线性推算）。请求失败返回 null。
  static Future<_SearchPage?> _requestSearchPage(
    String keyword, {
    required int page,
    required int count,
    required int offset,
    required bool liveApi,
    _DouyinSearchSession? session,
  }) async {
    // 抖音从 2026-12 起对搜索接口做签名校验：query 必须带与请求头 UA、浏览器
    // 指纹一致的 a_bogus，否则返回 status 0 + 空 data（verify_check）。
    // 签名覆盖「最终发出」的那串 query，签完不能再排序/重新编码。
    final cookieHeader = await _getCookie();
    final verifyFp = _cookieValue(cookieHeader, 's_v_web_id') ?? '';

    final headers = <String, dynamic>{
      ...defaultHeaders,
      'User-Agent': searchUserAgent,
      'Referer': searchUrlOf(keyword),
      'Origin': 'https://www.douyin.com',
      'Sec-Fetch-Dest': 'empty',
      'Sec-Fetch-Mode': 'cors',
      'Sec-Fetch-Site': 'same-origin',
    };
    // 登录 cookie 常不带 ttwid（浏览器首次访问才下发），缺了会被判 verify_check
    var cookie = cookieHeader;
    if ((_cookieValue(cookie, 'ttwid') ?? '').isEmpty) {
      final ttwid = await DouyinGuestTtwid.get();
      if (ttwid != null && ttwid.isNotEmpty) cookie = cookie.isEmpty ? ttwid : '$cookie; $ttwid';
    }
    if (cookie.isNotEmpty) headers['Cookie'] = cookie;

    final label = liveApi ? 'live' : 'stream';
    _SearchPage? result;
    // verify_check 常是会话级偶发状态（参考实现也按「稍后重试」处理）：
    // 换一个 msToken 再试一次，仍不过就交给界面提示。
    for (var attempt = 0; attempt < 2; attempt++) {
      final msToken = _resolveMsToken(cookieHeader, refresh: attempt > 0);
      final params = <String, String>{
        'device_platform': 'webapp',
        'aid': '6383',
        'channel': 'channel_pc_web',
        'search_channel': 'aweme_live',
        if (liveApi) ...{
          'search_source': 'switch_tab',
          'query_correct_type': '1',
          'is_filter_search': '0',
          'from_group_id': '',
        },
        'keyword': keyword,
        'offset': offset.toString(),
        'count': count.toString(),
        // 与签名 browserInfo 对齐的指纹参数（桌面 Chrome 116 / QQ 浏览器）
        'pc_client_type': '1',
        'version_code': '190500',
        'version_name': '19.5.0',
        'cookie_enabled': 'true',
        'screen_width': '1920',
        'screen_height': '1080',
        'browser_language': 'zh-CN',
        'browser_platform': 'Win32',
        'browser_name': 'Chrome',
        'browser_version': '116.0.0.0',
        'browser_online': 'true',
        'engine_name': 'Blink',
        'engine_version': '116.0.0.0',
        'os_name': 'Windows',
        'os_version': '10',
        'platform': 'PC',
        if (verifyFp.isNotEmpty) ...{'verifyFp': verifyFp, 'fp': verifyFp},
        if (page > 1 && session?.searchId != null) 'search_id': session!.searchId!,
        'msToken': msToken,
      };

      final uri = Uri.https(
        'www.douyin.com',
        liveApi ? '/aweme/v1/web/live/search/' : '/aweme/v1/web/general/search/stream/',
        params,
      );
      // UA 必须与请求头完全一致（参与签名摘要）
      final signature = DouyinSearchSign.sign(uri.query, searchUserAgent);
      final url = '$uri&a_bogus=${Uri.encodeComponent(signature)}';

      try {
        final response = await HttpClient.instance.dio.get<String>(
          url,
          options: Options(responseType: ResponseType.plain, headers: headers),
        );
        // 服务端通过 x-ms-token 下发本轮会话 token，后续页/重试要沿用它
        final issuedToken = response.headers.value('x-ms-token');
        if (issuedToken != null && issuedToken.isNotEmpty) {
          _msTokenCache = issuedToken;
          _msTokenOwner = cookieHeader;
        }
        result = _parseDocuments(_decodeHttpChunks(response.data ?? ''));
        CoreLog.i(
          'douyin search($label) try$attempt: rooms=${result.rooms.length} '
          'cursor=${result.cursor} hasMore=${result.hasMore} status=${result.statusCode} '
          'verify=${result.verifyCheck}',
        );
        // release 包里 CoreLog 不进 logcat，留一行 debugPrint 便于现场排查
        debugPrint('[douyin-search] $label try$attempt rooms=${result.rooms.length} '
            'status=${result.statusCode} verify=${result.verifyCheck}');
        if (result.requiresLogin) {
          // 游客 ttwid 被判成「未登录」：先作废缓存，下次搜索换一份新凭证再试
          if (_cookieIsAnonymous) DouyinGuestTtwid.invalidate();
          throw DouyinSearchLoginRequiredException(result.statusMessage);
        }
        if (!result.verifyCheck) return result;
      } on DouyinSearchLoginRequiredException {
        rethrow;
      } catch (e) {
        CoreLog.w('douyin search($label) try$attempt failed: $e');
        return null;
      }
    }
    // 两次都 verify_check：原样返回，由上层决定提示 + 网页搜索兜底
    return result;
  }

  /// 搜索结果页 URL（作为 Referer，与浏览器行为一致）。
  static String searchUrlOf(String keyword) =>
      'https://www.douyin.com/search/${Uri.encodeComponent(keyword)}?type=live';

  /// 解析 cookie 里的某个字段（名字大小写敏感，抖音都是小写键）。
  static String? _cookieValue(String cookie, String name) {
    for (final piece in cookie.split(';')) {
      final separator = piece.indexOf('=');
      if (separator <= 0) continue;
      if (piece.substring(0, separator).trim() == name) {
        return piece.substring(separator + 1).trim();
      }
    }
    return null;
  }

  /// 每个账号（cookie 快照）复用同一个 msToken：签名与 Cookie 必须一致，
  /// 每次请求都换新会让服务端把会话判为不一致。
  static String _msTokenCache = '';
  static String _msTokenOwner = '';

  static String _resolveMsToken(String cookie, {bool refresh = false}) {
    final fromCookie = _cookieValue(cookie, 'msToken');
    if (fromCookie != null && fromCookie.isNotEmpty) return fromCookie;
    if (refresh || _msTokenCache.isEmpty || _msTokenOwner != cookie) {
      _msTokenCache = DouyinSearchSign.generateMsToken();
      _msTokenOwner = cookie;
    }
    return _msTokenCache;
  }

  static Future<List<LiveRoom>> _searchByPartition(String keyword, int page, int pageSize) async {
    final headers = await _getHeaders(keyword);

    final result = await HttpClient.instance.getJson(
      'https://live.douyin.com/webcast/web/partition/search/',
      queryParameters: {'keyword': keyword, 'aid': '6383'},
      header: headers,
    );

    final data = _asMap(result['data']);

    final partitions = data?['SearchResult'];

    if (partitions is! List || partitions.isEmpty) {
      CoreLog.w('douyin search(partition) empty for: $keyword');
      return [];
    }

    final merged = <LiveRoom>[];
    final seen = <String>{};

    for (var i = 0; i < partitions.length && i < 3; i++) {
      final partitionItem = _asMap(partitions[i]);

      if (partitionItem == null) {
        continue;
      }

      final partition = _asMap(partitionItem['partition']);

      if (partition == null) {
        continue;
      }

      final partitionId = partition['id_str']?.toString();
      final partitionType = partition['type'];

      if (partitionId == null || partitionId.isEmpty || partitionType == null) {
        continue;
      }

      try {
        final rooms = await _getPartitionRooms(partitionId, partitionType.toString(), page: page, pageSize: pageSize);

        for (final room in rooms) {
          if (seen.contains(room.roomId)) {
            continue;
          }

          seen.add(room.roomId!);

          if (room.area == null || room.area!.isEmpty) {
            merged.add(room.copyWith(area: partition['title']?.toString() ?? keyword));
          } else {
            merged.add(room);
          }

          if (merged.length >= pageSize) {
            return merged;
          }
        }
      } catch (e) {
        CoreLog.error(e);
      }
    }

    return merged;
  }

  static Future<List<LiveRoom>> _getPartitionRooms(
    String partition,
    String partitionType, {
    required int page,
    required int pageSize,
  }) async {
    final count = pageSize.clamp(1, 50).toInt();
    final params = {
      'aid': '6383',
      'app_name': 'douyin_web',
      'live_id': '1',
      'device_platform': 'web',
      'language': 'zh-CN',
      'browser_language': 'zh-CN',
      'browser_platform': 'Win32',
      'browser_name': 'Chrome',
      'browser_version': '120.0.0.0',
      'partition': partition,
      'partition_type': partitionType,
      'count': count.toString(),
      'offset': ((page - 1) * count).toString(),
      'cookie_enabled': 'true',
      'screen_width': '1920',
      'screen_height': '1080',
    };

    final headers = await _getHeaders('');

    final urls = [
      'https://live.douyin.com/webcast/web/partition/detail/room/v2/',
      'https://webcast.amemv.com/webcast/web/partition/detail/room/v2/',
    ];

    for (final url in urls) {
      try {
        final result = await HttpClient.instance.getJson(url, queryParameters: params, header: headers);

        if (result['status_code'] != 0) {
          continue;
        }

        final data = _asMap(result['data']);
        final list = data?['data'];

        if (list is! List || list.isEmpty) {
          continue;
        }

        final rooms = <LiveRoom>[];

        for (final item in list) {
          final itemMap = _asMap(item);

          if (itemMap == null) {
            continue;
          }

          final room = _asMap(itemMap['room']);

          if (room == null) {
            continue;
          }

          final owner = _asMap(room['owner']) ?? {};
          final cover = _asMap(room['cover']) ?? {};
          final avatar = _asMap(owner['avatar_thumb']) ?? {};
          final coverList = cover['url_list'];
          final avatarList = avatar['url_list'];

          final coverUrl = coverList is List && coverList.isNotEmpty ? coverList.first.toString() : '';

          final avatarUrl = avatarList is List && avatarList.isNotEmpty ? avatarList.first.toString() : '';

          final webRid = _firstNonEmpty([itemMap['web_rid'], owner['web_rid']]);

          final roomId = room['id_str']?.toString();

          if (roomId == null || roomId.isEmpty) {
            continue;
          }

          final rid = webRid.isNotEmpty ? webRid : roomId;

          final totalViewers = douyinTotalViewers(room);
          final onlineViewers = douyinOnlineViewers(room);
          final nativeAudience = totalViewers.isNotEmpty ? totalViewers : onlineViewers;

          rooms.add(
            LiveRoom(
              roomId: rid,
              title: room['title']?.toString() ?? '',
              cover: coverUrl,
              nick: owner['nickname']?.toString() ?? '',
              avatar: avatarUrl,
              platform: Sites.douyinSite,
              area: itemMap['tag_name']?.toString() ?? '',
              status: true,
              liveStatus: LiveStatus.live,
              watching: nativeAudience,
              totalViewers: totalViewers,
              onlineViewers: onlineViewers,
              audienceMetricType: totalViewers.isNotEmpty
                  ? AudienceMetricType.totalViewers
                  : AudienceMetricType.onlineViewers,
              link: 'https://live.douyin.com/$rid',
            ),
          );
        }

        return rooms;
      } catch (e) {
        CoreLog.error(e);
      }
    }

    return [];
  }

  static Future<List<LiveRoom>> search(String keyword, {int page = 1, int pageSize = 30}) async {
    final kw = keyword.trim();
    final normalizedPage = page < 1 ? 1 : page;
    final normalizedPageSize = pageSize.clamp(1, 50).toInt();

    if (kw.isEmpty) {
      return [];
    }

    // 后续页只认同一轮（页号连续）的会话；页号不连续说明这一轮已被新的搜索或
    // 刷新覆盖，没有可用游标，退回按 pageSize 线性推算 offset。
    var session = _sessions[kw];
    if (normalizedPage == 1 || session == null || session.nextPage != normalizedPage) {
      session = null;
    } else if (session.exhausted) {
      return [];
    }

    try {
      if (session != null) {
        // 游标只在首屏命中的那个接口内有意义：有会话就只走它，不再三级回退
        // （换个接口拿到的不是同一份结果的下一页）。
        return await _searchSessionPage(kw, normalizedPage, session);
      }

      var verifyBlocked = false;
      for (final liveApi in [true, false]) {
        final result = await _requestSearchPage(
          kw,
          page: normalizedPage,
          count: normalizedPageSize,
          offset: normalizedPageSize * (normalizedPage - 1),
          liveApi: liveApi,
        );
        if (result == null) continue;
        // 风控校验未过：接口通但 data 恒空，先记下来，靠分区检索再兜一次
        if (result.verifyCheck) {
          verifyBlocked = true;
          continue;
        }
        if (result.rooms.isEmpty) continue;

        final created = _DouyinSearchSession(source: liveApi ? _sourceLive : _sourceStream, pageSize: normalizedPageSize);
        created.advance(page: normalizedPage, offset: 0, result: result);
        _rememberSession(kw, created);
        return result.rooms;
      }

      final rooms = await _searchByPartition(kw, normalizedPage, normalizedPageSize);
      if (rooms.isEmpty && verifyBlocked) {
        // 三条路都空、且原生接口明确报 verify_check：不是「没这个房间」，
        // 是接口缺签名被风控。交给界面引导用户走网页搜索。
        throw const DouyinSearchVerifyCheckException();
      }
      // 分区检索没有游标，但同样按轮记录页号，刷新后的旧页号不会串进来。
      _rememberSession(
        kw,
        _DouyinSearchSession(source: _sourcePartition, pageSize: normalizedPageSize)
          ..advanceLinear(normalizedPage, rooms.length),
      );
      return rooms;
    } on DouyinSearchLoginRequiredException {
      // 抖音要求登录：不能当成「没搜到」吞掉，交给界面提示用户去登录。
      rethrow;
    } on DouyinSearchVerifyCheckException {
      // 风控校验拦截：同样要提示，且给出网页搜索兜底入口。
      rethrow;
    } catch (e) {
      CoreLog.error(e);
      return [];
    }
  }

  /// 按会话取后续页：live / stream 沿用游标与 search_id，分区检索按页号线性翻。
  static Future<List<LiveRoom>> _searchSessionPage(
    String keyword,
    int page,
    _DouyinSearchSession session,
  ) async {
    if (session.source == _sourcePartition) {
      final rooms = await _searchByPartition(keyword, page, session.pageSize);
      if (identical(_sessions[keyword], session)) session.advanceLinear(page, rooms.length);
      return rooms;
    }

    final offset = session.offsetFor(page);
    final result = await _requestSearchPage(
      keyword,
      page: page,
      count: session.pageSize,
      offset: offset,
      liveApi: session.source == _sourceLive,
      session: session,
    );
    // 迟到的旧响应（这一轮已被刷新覆盖）不能改写新一轮的分页状态。
    if (result != null && identical(_sessions[keyword], session)) {
      session.advance(page: page, offset: offset, result: result);
    }
    return result?.rooms ?? const [];
  }

  static void _rememberSession(String keyword, _DouyinSearchSession session) {
    _sessions
      ..remove(keyword)
      ..[keyword] = session;
    // 只保留最近的少量关键字，避免长会话里无限占用内存。
    while (_sessions.length > _DouyinSearchSession.maxSessions) {
      _sessions.remove(_sessions.keys.first);
    }
  }
}

/// 一页搜索结果：房间列表 + 服务端分页信息。
class _SearchPage {
  const _SearchPage({
    required this.rooms,
    required this.rowCount,
    this.cursor,
    this.hasMore,
    this.searchId = '',
    this.statusCode = 0,
    this.statusMessage = '',
    this.verifyCheck = false,
  });

  final List<LiveRoom> rooms;

  /// 接口返回的原始行数（归一化、去重之前）；接口没给游标时按它推进 offset。
  final int rowCount;

  /// 服务端给出的下一页 offset。
  final int? cursor;

  final bool? hasMore;

  /// log_pb.impr_id，翻页时作为 search_id 带上。
  final String searchId;

  /// 接口业务状态码。抖音从 2026-12 起对搜索加了登录校验：游客（只有 ttwid）
  /// 一律返回 2483「请先登录，再继续搜索吧」，live / stream 两条接口都一样。
  final int statusCode;

  final String statusMessage;

  /// 风控校验未通过。接口返回 status 0 + 空 data，但 search_nil_info 标记
  /// `verify_check`——缺少 a_bogus 签名，任何关键词都搜不出东西。
  final bool verifyCheck;

  bool get requiresLogin => statusCode == 2483;
}

/// 抖音搜索要求登录（status_code 2483）。调用方应提示用户去登录，而不是
/// 当成「没搜到」——否则用户会以为直播间不存在。
class DouyinSearchLoginRequiredException implements Exception {
  const DouyinSearchLoginRequiredException([this.statusMessage = '']);

  final String statusMessage;

  @override
  String toString() =>
      'Douyin search requires sign-in (2483${statusMessage.isEmpty ? '' : ': $statusMessage'})';
}

/// 抖音搜索被风控校验拦截（`verify_check`）：接口能调通，但 data 恒为空。
/// 已在登录状态下也一样——不是登录态问题，是这个接口缺签名。界面应引导到网页搜索。
class DouyinSearchVerifyCheckException implements Exception {
  const DouyinSearchVerifyCheckException();

  @override
  String toString() => 'Douyin search blocked by verify_check (missing a_bogus signature)';
}

/// 一轮搜索（同一关键字的一次刷新）的分页状态；刷新首屏时整体替换。
///
/// 抖音的下一页 offset 必须原样使用上一页响应里的 cursor（按 pageSize 线性推算
/// 会漏项、重复），翻页还要带上首屏返回的 search_id，否则服务端会当成新一轮搜索。
class _DouyinSearchSession {
  _DouyinSearchSession({required this.source, required this.pageSize});

  /// 最多同时保留多少个关键字的会话。
  static const int maxSessions = 8;

  /// 首屏结果来自哪个接口；游标只在同一接口内有意义，后续页必须沿用它。
  final String source;
  final int pageSize;

  int nextOffset = 0;
  int nextPage = 1;
  String? searchId;

  /// 服务端已明确没有下一页。
  bool exhausted = false;

  /// 请求第 [page] 页应使用的 offset。
  int offsetFor(int page) => page == 1 ? 0 : nextOffset;

  /// 用 live / stream 接口的一页成功响应推进分页状态。
  void advance({required int page, required int offset, required _SearchPage result}) {
    if (result.searchId.isNotEmpty) searchId = result.searchId;
    // 有游标时必须原样续接；接口没给游标时才按原始行数推进。
    final next = result.cursor ?? offset + result.rowCount;
    final more = result.hasMore ?? (result.rowCount >= pageSize);
    // 还有下一页但游标没动：再请求只会拿回同一页，按到底处理。
    exhausted = !more || next <= offset;
    nextOffset = next;
    nextPage = page + 1;
  }

  /// 分区检索没有游标：只按页号线性推进。
  void advanceLinear(int page, int rowCount) {
    exhausted = rowCount == 0;
    nextOffset = page * pageSize;
    nextPage = page + 1;
  }
}
