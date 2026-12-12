import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:pure_live/common/index.dart';
import 'package:pure_live/model/live_category.dart';
import 'package:pure_live/model/live_anchor_item.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/model/live_play_quality.dart';
import 'package:pure_live/core/interface/live_site.dart';
import 'package:pure_live/core/common/convert_helper.dart';
import 'package:pure_live/core/interface/live_danmaku.dart';
import 'package:pure_live/core/danmaku/bilibili_danmaku.dart';
import 'package:pure_live/modules/live_play/controllers/player_controller.dart';
import 'package:pure_live/player/utils/cdn_speed_test.dart';

class BiliBiliSite implements LiveSite {
  @override
  String id = Sites.bilibiliSite;

  @override
  String name = "哔哩哔哩直播";
  String get cookie => SettingsService.to.cookieManager.bilibiliCookie.v;
  int get userId => SettingsService.to.cookieManager.bilibiliUid.v;
  @override
  LiveDanmaku getDanmaku() => BiliBiliDanmaku();

  static const String kDefaultUserAgent =
      "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/138.0.0.0 Safari/537.36";
  static const String kDefaultReferer = "https://live.bilibili.com/";

  // buvid 与账号无关，是设备级标识：做成静态，避免 Sites.of 每次新建站点
  // 实例后、列表批量刷新时每个房间都重新请求一次 spi 接口。
  static String buvid3 = "";
  static String buvid4 = "";
  String accessId = "";
  Future<Map<String, String>> getHeader() async {
    if (buvid3.isEmpty) {
      var buvidInfo = await getBuvid();
      buvid3 = buvidInfo["b_3"] ?? "";
      buvid4 = buvidInfo["b_4"] ?? "";
    }
    return cookie.isEmpty
        ? {"user-agent": kDefaultUserAgent, "referer": kDefaultReferer, "cookie": 'buvid3=$buvid3;buvid4=$buvid4;'}
        : {
            "cookie": cookie.contains("buvid3") ? cookie : "$cookie;buvid3=$buvid3;buvid4=$buvid4;",
            "user-agent": kDefaultUserAgent,
            "referer": kDefaultReferer,
          };
  }

  @override
  Future<List<LiveCategory>> getCategores(int page, int pageSize) async {
    try {
      List<LiveCategory> categories = [];
      var result = await HttpClient.instance.getJson(
        "https://api.live.bilibili.com/room/v1/Area/getList",
        queryParameters: {"need_entrance": 1, "parent_id": 0},
        header: await getHeader(),
      );
      for (var item in result["data"]) {
        List<LiveArea> subs = [];
        for (var subItem in item["list"]) {
          var subCategory = LiveArea(
            areaId: subItem["id"].toString(),
            areaName: asT<String?>(subItem["name"]) ?? "",
            areaType: asT<String?>(subItem["parent_id"]) ?? "",
            typeName: asT<String?>(subItem["parent_name"]) ?? "",
            areaPic: "${asT<String?>(subItem["pic"]) ?? ""}@100w.png",
            platform: Sites.bilibiliSite,
          );
          subs.add(subCategory);
        }
        var category = LiveCategory(children: subs, id: item["id"].toString(), name: asT<String?>(item["name"]) ?? "");
        categories.add(category);
      }
      return categories;
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    try {
      const baseUrl = "https://api.live.bilibili.com/xlive/web-interface/v1/second/getList";
      var url =
          "$baseUrl?platform=web&parent_area_id=${category.areaType}&area_id=${category.areaId}&sort_type=&page=$page&w_webid=${await getAccessId()}";

      var queryParams = await getWbiSign(url);
      var result = await HttpClient.instance.getJson(baseUrl, queryParameters: queryParams, header: await getHeader());
      if (result["code"] == -352) {
        throw Exception(result);
      }
      var items = <LiveRoom>[];
      for (var item in result["data"]["list"]) {
        var roomItem = LiveRoom(
          roomId: item["roomid"].toString(),
          title: item["title"].toString(),
          cover: "${item["cover"]}@400w.jpg",
          nick: item["uname"].toString(),
          avatar: item["face"].toString(),
          watching: item["online"].toString(),
          popularity: item["online"].toString(),
          audienceMetricType: AudienceMetricType.popularity,
          liveStatus: LiveStatus.live,
          area: item["area_name"].toString(),
          status: true,
          platform: Sites.bilibiliSite,
        );
        items.add(roomItem);
      }
      return items;
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  /// 取流公共参数：对齐官方网页 PC 端（PiliPlus 同款）——platform=web +
  /// codec 含 av1 + ptype/panorama/web_location + WBI 签名。
  /// 注意：匿名态服务端仍可能把 current_qn 钳到低档（如原画→250），
  /// 那是登录态问题；本参数集保证与网页同源，登录后 cookie 生效即原画。
  Future<Map<String, String>> _playUrlQuery(LiveRoom detail, {int? qn}) async {
    const baseUrl = "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo";
    final query = <String, String>{
      "room_id": detail.roomId.toString(),
      "protocol": "0,1",
      "format": "0,1,2",
      "codec": "0,1,2",
      "platform": "web",
      "ptype": "8",
      "dolby": "5",
      "panorama": "1",
      "web_location": "444.8",
      if (qn != null) "qn": qn.toString(),
    };
    // 注意：Uri(queryParameters:) 的 toString() 自带前导 '?'，
    // 这里必须取 .query，否则 URL 变成 `...getRoomPlayInfo??room_id=...`，
    // 签名时首个参数被解析成 `?room_id`，w_rid 永远对不上 → B站回 -400。
    return getWbiSign("$baseUrl?${Uri(queryParameters: query).query}");
  }

  /// 免 WBI 的取流参数（上游 3.1.19 同款精简集）。
  /// WBI 风控（-352）或密钥接口异常时用它兜底——直播取流本身并不强制签名。
  Map<String, String> _unsignedPlayUrlQuery(LiveRoom detail, {int? qn}) {
    return {
      "room_id": detail.roomId.toString(),
      "protocol": "0,1",
      "format": "0,1,2",
      "codec": "0,1,2",
      "qn": (qn ?? 0).toString(),
      "platform": "web",
      "ptype": "8",
      "dolby": "5",
      "panorama": "1",
      "mask": "0",
      "no_playurl": "0",
    };
  }

  /// 取流接口统一入口：先按官方网页参数（含 WBI 签名）请求，拿不到
  /// `playurl_info` 或抛异常时，退回免签名参数集再试一次。
  ///
  /// 这样做的原因：B站列表接口不走 WBI，WBI 一旦被风控/降级（nav 不返回
  /// wbi_img、签名过期、-352），表现出来的就是「首页能刷出房间，点进去
  /// 每个房间都提示读取视频信息失败」，很难从现象定位到签名层。
  Future<Map<String, dynamic>> _fetchPlayInfo(LiveRoom detail, {int? qn}) async {
    const baseUrl = "https://api.live.bilibili.com/xlive/web-room/v2/index/getRoomPlayInfo";
    // 三级兜底：
    //   1) 官方网页参数 + WBI 签名（有登录态时能拿原画）
    //   2) 免签名参数（WBI 被风控 / 密钥失效时仍可播放）
    //   3) 免签名且不带 qn（匿名请求原画时 B站直接返回 playurl_info=null，
    //      不带 qn 会按会话允许的最高档下发，播放器不至于整场失败）
    final candidates = <(String tag, Map<String, String> query)>[];
    candidates.add(('签名', await _signedQueryOrEmpty(detail, qn)));
    candidates.add(('免签名', _unsignedPlayUrlQuery(detail, qn: qn)));
    if (qn != null && qn > 0) {
      candidates.add(('免签名-不限档', _unsignedPlayUrlQuery(detail)));
    }

    Object? lastError;
    // 最后一轮「接口正常返回但没有 playurl」的响应：用于区分「付费/会员专属」
    // 「未开播」「需要密码」等真实原因，避免一律报「读取视频信息失败」。
    Map<String, dynamic>? lastData;
    for (var attempt = 0; attempt < candidates.length; attempt++) {
      final (tag, query) = candidates[attempt];
      if (query.isEmpty) continue;
      try {
        final result = await HttpClient.instance.getJson(
          baseUrl,
          queryParameters: query,
          header: await getHeader(),
        );
        if (_playUrlPayload(result) != null) {
          if (attempt > 0) {
            debugPrint('[bilibili-playurl] 第 ${attempt + 1} 级兜底（$tag）取流成功');
          }
          return Map<String, dynamic>.from(result as Map);
        }
        final code = result is Map ? result["code"] : null;
        final message = result is Map ? result["message"] : null;
        final data = result is Map ? result["data"] : null;
        final liveStatus = data is Map ? data["live_status"] : null;
        debugPrint(
          '[bilibili-playurl] $tag 请求无 playurl_info: '
          'code=$code message=$message live_status=$liveStatus qn=${qn ?? "-"}',
        );
        if (data is Map) lastData = Map<String, dynamic>.from(data);
        lastError = BiliPlayApiException('code=$code message=$message');
        if (attempt == 0) kImgKey = '';
      } catch (error) {
        debugPrint('[bilibili-playurl] $tag 请求异常: $error');
        lastError = error;
        if (attempt == 0) kImgKey = '';
      }
    }
    // 三级兜底全试过仍无流：先看是不是平台主动拒绝下发——这种情况换参数、
    // 换签名都不会有用，必须让用户知道真实原因。
    final restriction = _detectRestriction(lastData);
    if (restriction != null) throw restriction;
    throw BiliPlayApiException('取流接口不可用：$lastError');
  }

  /// 平台主动不下发流时的原因分类；不属于这些情况返回 null。
  ///
  /// 判据来自官方播放器文档 RoomInfo：
  /// - `all_special_types` 含 **1 = 付费**（如「迷影社」这类放映厅会员专属房，
  ///   非大会员 `playurl_info.playurl` 恒为 null，换任何参数都拿不到）
  /// - `is_locked` = 直播间已封禁
  /// - `encrypted` 且未 `pwd_verified` = 需要房间密码
  /// - `live_status != 1` = 未开播 / 轮播（`live_status` 2=轮播）
  static BiliRoomRestrictedException? _detectRestriction(Map<String, dynamic>? data) {
    if (data == null) return null;
    final specialTypes = (data['all_special_types'] as List?) ?? const [];
    final isPaid = specialTypes.any((e) => e.toString() == '1');
    if (isPaid) return BiliRoomRestrictedException(BiliRoomRestriction.paid);

    if (data['is_locked'] == true) {
      return BiliRoomRestrictedException(BiliRoomRestriction.locked);
    }
    if (data['encrypted'] == true && data['pwd_verified'] != true) {
      return BiliRoomRestrictedException(BiliRoomRestriction.needPassword);
    }
    final liveStatus = data['live_status'];
    if (liveStatus is num && liveStatus.toInt() != 1) {
      return BiliRoomRestrictedException(
        liveStatus.toInt() == 2 ? BiliRoomRestriction.carousel : BiliRoomRestriction.offline,
      );
    }
    return null;
  }

  /// 签名参数；WBI 密钥拿不到时返回空表，让调用方直接跳到免签名兜底。
  Future<Map<String, String>> _signedQueryOrEmpty(LiveRoom detail, int? qn) async {
    try {
      return await _playUrlQuery(detail, qn: qn);
    } catch (error) {
      debugPrint('[bilibili-playurl] WBI 签名失败，跳过签名请求: $error');
      return const {};
    }
  }

  /// 从接口响应里取出 `data.playurl_info.playurl`，结构不对时返回 null。
  static Map<String, dynamic>? _playUrlPayload(dynamic result) {
    if (result is! Map) return null;
    final data = result["data"];
    if (data is! Map) return null;
    final info = data["playurl_info"];
    if (info is! Map) return null;
    final playurl = info["playurl"];
    if (playurl is! Map) return null;
    return Map<String, dynamic>.from(playurl);
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({required LiveRoom detail}) async {
    final qualities = <LivePlayQuality>[];
    final result = await _fetchPlayInfo(detail);
    final playUrl = _playUrlPayload(result)!;
    final qualitiesMap = <int, String>{};
    for (var item in (playUrl["g_qn_desc"] as List?) ?? const []) {
      if (item is! Map) continue;
      final qn = int.tryParse(item["qn"]?.toString() ?? "") ?? 0;
      if (qn <= 0) continue;
      qualitiesMap[qn] = (item["desc"] ?? "未知清晰度").toString();
    }
    // accept_qn 按编码/格式分组返回且各组不一致，取全部组的并集，
    // 避免只读 codec[0] 漏掉某编码独有的档位（如 av1 的 4K/2K）
    final qnSet = <int>{};
    for (var streamItem in (playUrl["stream"] as List?) ?? const []) {
      if (streamItem is! Map) continue;
      for (var formatItem in (streamItem["format"] as List?) ?? const []) {
        if (formatItem is! Map) continue;
        for (var codecItem in (formatItem["codec"] as List?) ?? const []) {
          if (codecItem is! Map) continue;
          for (var qn in (codecItem["accept_qn"] as List?) ?? const []) {
            final v = int.tryParse(qn.toString()) ?? 0;
            if (v > 0) qnSet.add(v);
          }
        }
      }
    }
    final sortedQn = qnSet.toList()..sort((a, b) => b.compareTo(a));
    for (var item in sortedQn) {
      qualities.add(LivePlayQuality(quality: qualitiesMap[item] ?? "未知清晰度", data: item));
    }
    return qualities;
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async {
    try {
      final requestedQn = quality.data is int ? quality.data as int : 0;
      final result = await _fetchPlayInfo(detail, qn: requestedQn);
      final playUrl = _playUrlPayload(result)!;

      // 展开 协议(stream)→格式(format)→编码(codec)→CDN(host) 全部组合，
      // 保留编码/格式/CDN/实际档位供排序：确认档优先 + 编码偏好 + CDN 测速优选。
      final entries = <({String url, String codec, String host, String format, int currentQn})>[];
      final streamList = (playUrl["stream"] as List?) ?? const [];
      for (var streamItem in streamList) {
        if (streamItem is! Map) continue;
        final formatList = (streamItem["format"] as List?) ?? const [];
        for (var formatItem in formatList) {
          if (formatItem is! Map) continue;
          final codecList = (formatItem["codec"] as List?) ?? const [];
          final format = (formatItem["format_name"] ?? "").toString().toLowerCase();
          for (var codecItem in codecList) {
            if (codecItem is! Map) continue;
            var urlList = codecItem["url_info"];
            var baseUrl = codecItem["base_url"].toString();
            final codec = (codecItem["codec_name"] ?? "").toString().toLowerCase();
            // 服务端实际下发档位：匿名/风控时会低于请求档（如原画请求回 250）
            final currentQn = int.tryParse(codecItem["current_qn"]?.toString() ?? "") ?? requestedQn;
            for (var urlItem in urlList) {
              final host = urlItem["host"].toString();
              entries.add((
                url: "$host$baseUrl${urlItem["extra"]}",
                codec: codec,
                host: host,
                format: format,
                currentQn: currentQn,
              ));
            }
          }
        }
      }

      final preferHEVC = SettingsService.to.player.preferHEVC.v;
      Map<String, int> latency = const {};
      if (SettingsService.to.player.enableCdnSpeedTest.v && entries.isNotEmpty) {
        try {
          latency = await CdnSpeedTest.measure(entries.map((e) => e.host));
        } catch (_) {
          // 测速失败不影响取流，退化为默认排序
        }
      }

      int rank({required String url, required String codec, required String host, required String format, required int currentQn}) {
        // 第一优先级：服务端确认档位 == 请求档的 URL 整组前置，
        // 避免把被降档（current_qn < 请求 qn）的转码流当原画播
        final tier = currentQn == requestedQn ? 0 : 1000;
        // mCDN 是 P2P 回源节点，稳定性差，一律沉底
        if (url.contains("mcdn")) return tier + 4;
        // HEVC 的 flv 线路实测拿不到视频轨（mpv 解析后 video-params 为空、
        // 只有声音没有画面），排到 ts/fmp4/hls 之后，避免开局先黑屏一轮。
        if (codec == 'hevc' && format == 'flv') return tier + 2;
        // 编码偏好：非偏好编码排后（同清晰度 HEVC 省约一半带宽）
        final preferCodec = preferHEVC ? 'hevc' : 'avc';
        if (codec.isNotEmpty && codec != preferCodec) return tier + 1;
        // CDN 延迟（未测速/未知时 0，不参与）
        final l = latency[host] ?? 0;
        if (l > 0) return tier + 100 + (l ~/ 100).clamp(0, 50);
        return tier;
      }

      entries.sort((a, b) {
        final ra = rank(url: a.url, codec: a.codec, host: a.host, format: a.format, currentQn: a.currentQn);
        final rb = rank(url: b.url, codec: b.codec, host: b.host, format: b.format, currentQn: b.currentQn);
        if (ra != rb) return ra.compareTo(rb);
        return 0;
      });
      if (entries.isNotEmpty && entries.first.currentQn != requestedQn) {
        final actualQn = entries.first.currentQn;
        debugPrint(
          '[bilibili-playurl] server clamped qn: requested=$requestedQn actual=$actualQn '
          '(anonymous/risk-control; login cookie unlocks higher tier)',
        );
        // 已登录却被降档：多半是 cookie 过期被当成匿名会话，提醒一次
        _alertIfLoginClamped(result, requestedQn, actualQn);
      }
      return entries.map((e) => e.url).toList();
    } on BiliRoomRestrictedException {
      // 平台限制必须原样抛出：调用方靠类型给出真实原因（付费房 / 封禁 / 需密码），
      // 包成普通 Exception 就退回笼统的「读取视频信息失败」了。
      rethrow;
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  /// 已登录（本地有 B站 cookie）却只拿到低档时提示：cookie 过期会被当作匿名会话，
  /// 原画（qn 10000 及以上）请求会被平台回落到 250 等低档。
  void _alertIfLoginClamped(dynamic result, int requestedQn, int actualQn) {
    if (actualQn >= requestedQn) return;
    final cookie = SettingsService.to.cookieManager.bilibiliCookie.v.trim();
    if (cookie.isEmpty) return;
    final maxQn = _maxAcceptQn(result);
    // 只在请求的是该房间最高档时提醒，用户主动选低清晰度不该误报
    if (maxQn == null || requestedQn < maxQn) return;
    QualityAlertService.to.reportClamped(
      platform: Sites.bilibiliSite,
      platformName: '哔哩哔哩',
      requested: biliQnLabel(requestedQn),
      actual: biliQnLabel(actualQn),
    );
  }

  /// 该房间可选的最大 qn（各编码/格式分组的 accept_qn 并集）。
  static int? _maxAcceptQn(dynamic result) {
    final playUrl = _playUrlPayload(result);
    if (playUrl == null) return null;
    int? maxQn;
    try {
      for (final streamItem in playUrl["stream"] ?? const []) {
        for (final formatItem in streamItem["format"] ?? const []) {
          for (final codecItem in formatItem["codec"] ?? const []) {
            for (final qn in codecItem["accept_qn"] ?? const []) {
              final v = int.tryParse(qn.toString()) ?? 0;
              if (v > 0 && (maxQn == null || v > maxQn)) maxQn = v;
            }
          }
        }
      }
    } catch (_) {
      return null;
    }
    return maxQn;
  }

  /// B站 qn 码 → 展示名。
  static String biliQnLabel(int qn) {
    const map = <int, String>{
      30000: '杜比',
      20000: '4K',
      10000: '原画',
      401: '蓝光',
      250: '超清',
      150: '高清',
      80: '流畅',
    };
    return map[qn] ?? 'qn=$qn';
  }

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async {
    const primaryUrl = 'https://api.live.bilibili.com/xlive/web-interface/v1/webMain/getMoreRecList';
    Object? primaryError;

    // The former signed second/getListByArea endpoint now intermittently (and
    // for some routes consistently) returns code -352. The web homepage feed
    // is the current anonymous recommendation source and needs no WBI key.
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final result = await HttpClient.instance.getJson(
          primaryUrl,
          queryParameters: {'platform': 'web', 'page': page},
          header: await getHeader(),
        );
        return parseRecommendRooms(result);
      } catch (error) {
        primaryError = error;
        if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 180));
      }
    }

    // Retain a separate anonymous API as a bounded fallback. It currently
    // accepts page sizes up to 30 and returns the same room fields.
    try {
      final result = await HttpClient.instance.getJson(
        'https://api.live.bilibili.com/room/v1/Area/getListByAreaID',
        queryParameters: {
          'areaId': 0,
          'parent_area_id': 0,
          'sort': 'online',
          'pageSize': pageSize.clamp(1, 30),
          'page': page,
        },
        header: await getHeader(),
      );
      return parseRecommendRooms(result);
    } catch (fallbackError) {
      throw Exception('Bilibili recommend failed: primary=$primaryError; fallback=$fallbackError');
    }
  }

  /// Parses both the current webMain response and the legacy anonymous
  /// fallback. Kept pure so response-shape regressions can be unit tested.
  static List<LiveRoom> parseRecommendRooms(dynamic response) {
    if (response is! Map) throw const FormatException('Bilibili response is not an object');
    if (response['code'] != 0) {
      throw StateError('Bilibili API code=${response['code']}: ${response['message']}');
    }

    final data = response['data'];
    final dynamic rawList = data is Map ? data['recommend_room_list'] : data;
    if (rawList is! List) throw const FormatException('Bilibili recommendation list is missing');

    return rawList
        .whereType<Map>()
        .map((raw) {
          final item = Map<String, dynamic>.from(raw);
          final roomId = (item['roomid'] ?? item['room_id'])?.toString() ?? '';
          final cover = normalizeNetworkImageUrl((item['cover'] ?? item['user_cover'])?.toString());
          return LiveRoom(
            roomId: roomId,
            title: item['title']?.toString() ?? '',
            cover: cover.isEmpty ? '' : '$cover@400w.jpg',
            area: (item['area_v2_name'] ?? item['area_name'] ?? item['areaName'])?.toString() ?? '',
            nick: item['uname']?.toString() ?? '',
            avatar: normalizeNetworkImageUrl(item['face']?.toString()),
            watching: item['online']?.toString() ?? '',
            popularity: item['online']?.toString() ?? '',
            audienceMetricType: AudienceMetricType.popularity,
            liveStatus: LiveStatus.live,
            status: true,
            platform: Sites.bilibiliSite,
          );
        })
        .where((room) => room.roomId?.isNotEmpty == true)
        .toList(growable: false);
  }

  Future<Map<String, dynamic>> getRoomInfo({required String roomId}) async {
    const baseUrl = "https://api.live.bilibili.com/xlive/web-room/v1/index/getInfoByRoom";
    final url = "$baseUrl?room_id=$roomId";
    // WBI key 过期时该接口会返回 code=-352（风控）：重试一次并在重试前
    // 强制刷新 WBI key（上游 v3.1.2 同款处理）。
    Object? lastError;
    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final queryParams = await getWbiSign(url, forceRefresh: attempt > 0);
        final result = await HttpClient.instance.getJson(
          baseUrl,
          queryParameters: queryParams,
          header: await getHeader(),
        );
        if (result is Map && result['code'] != 0) {
          throw StateError('getInfoByRoom code=${result['code']}');
        }
        return result["data"];
      } catch (error) {
        lastError = error;
        if (attempt == 0) await Future<void>.delayed(const Duration(milliseconds: 180));
      }
    }
    throw StateError('Bilibili room info failed after WBI refresh: $lastError');
  }

  /// getInfoByRoom 里的主播粉丝数：anchor_info.relation_info.attention。
  /// 字段是单数 attention；复数的 attentions 属于搜索接口 live_room，
  /// 本接口没有该键（曾取错导致直播间信息长期缺这一行）。
  static String parseFollowersFromRoomInfo(dynamic roomInfo) {
    if (roomInfo is! Map) return '';
    final anchorInfo = roomInfo["anchor_info"];
    if (anchorInfo is! Map) return '';
    final relationInfo = anchorInfo["relation_info"];
    if (relationInfo is! Map) return '';
    return relationInfo["attention"]?.toString() ?? '';
  }

  /// 从直播间网页（live.bilibili.com/{realRoomId}）内嵌的
  /// `"relation_info":{"attention":<粉丝数>}` 抓取粉丝数。
  /// 与 getInfoByRoom 同一字段，仅在接口风控缺失 relation_info 时兜底。
  Future<String?> _fetchFollowersFromRoomPage(String realRoomId) async {
    if (realRoomId.isEmpty) return null;
    try {
      final html = await HttpClient.instance.getText(
        "https://live.bilibili.com/$realRoomId",
        header: await getHeader(),
      );
      final anchor = html.indexOf('"relation_info"');
      if (anchor < 0) return null;
      final end = anchor + 300 < html.length ? anchor + 300 : html.length;
      final match = RegExp(r'"attention"\s*:\s*(\d+)').firstMatch(html.substring(anchor, end));
      return match?.group(1);
    } catch (e) {
      debugPrint('Bilibili followers scrape failed: $e');
      return null;
    }
  }

  static String kImgKey = '';
  static String kSubKey = '';
  static DateTime? _wbiKeysUpdatedAt;
  static const List<int> mixinKeyEncTab = [
    46,
    47,
    18,
    2,
    53,
    8,
    23,
    32,
    15,
    50,
    10,
    31,
    58,
    3,
    45,
    35,
    27,
    43,
    5,
    49,
    33,
    9,
    42,
    19,
    29,
    28,
    14,
    39,
    12,
    38,
    41,
    13,
    37,
    48,
    7,
    16,
    24,
    55,
    40,
    61,
    26,
    17,
    0,
    1,
    60,
    51,
    30,
    4,
    22,
    25,
    54,
    21,
    56,
    59,
    6,
    63,
    57,
    62,
    11,
    36,
    20,
    34,
    44,
    52,
  ];
  Future<(String, String)> getWbiKeys({bool forceRefresh = false}) async {
    final cacheAge = _wbiKeysUpdatedAt == null ? null : DateTime.now().difference(_wbiKeysUpdatedAt!);
    if (!forceRefresh &&
        kImgKey.isNotEmpty &&
        kSubKey.isNotEmpty &&
        cacheAge != null &&
        cacheAge < const Duration(hours: 6)) {
      return (kImgKey, kSubKey);
    }
    // 获取最新的 img_key 和 sub_key。
    // 注意：nav 在未登录时返回 code=-101（账号未登录）但仍带 wbi_img；
    // 风控时可能 data 为空。这里只认 wbi_img 是否可用，不再硬解构 data，
    // 否则整条取流链路会以 NoSuchMethodError 形式直接失败。
    final resp = await HttpClient.instance.getJson(
      'https://api.bilibili.com/x/web-interface/nav',
      header: await getHeader(),
    );
    final data = resp is Map ? resp["data"] : null;
    final wbi = data is Map ? data["wbi_img"] : null;
    final imgUrl = wbi is Map ? (wbi["img_url"] ?? "").toString() : "";
    final subUrl = wbi is Map ? (wbi["sub_url"] ?? "").toString() : "";
    if (imgUrl.isEmpty || subUrl.isEmpty) {
      throw BiliPlayApiException(
        'WBI 密钥获取失败（nav code=${resp is Map ? resp["code"] : null} '
        'message=${resp is Map ? resp["message"] : null}）',
      );
    }
    var imgKey = imgUrl.substring(imgUrl.lastIndexOf('/') + 1).split('.').first;
    var subKey = subUrl.substring(subUrl.lastIndexOf('/') + 1).split('.').first;

    kImgKey = imgKey;
    kSubKey = subKey;
    _wbiKeysUpdatedAt = DateTime.now();

    return (imgKey, subKey);
  }

  String getMixinKey(String origin) {
    // 对 imgKey 和 subKey 进行字符顺序打乱编码
    return mixinKeyEncTab.fold("", (s, i) => s + origin[i]).substring(0, 32);
  }

  Future<Map<String, String>> getWbiSign(String url, {bool forceRefresh = false}) async {
    var (imgKey, subKey) = await getWbiKeys(forceRefresh: forceRefresh);

    // 为请求参数进行 wbi 签名
    var mixinKey = getMixinKey(imgKey + subKey);
    var currentTime = DateTime.now().millisecondsSinceEpoch ~/ 1000;

    var queryParams = Map<String, String>.from(Uri.parse(url).queryParameters);

    queryParams["wts"] = currentTime.toString(); // 添加 wts 字段

    //按照 key 重排参数
    Map<String, String> map = {};
    var sortedKeys = queryParams.keys.toList()..sort();
    for (var key in sortedKeys) {
      var value = queryParams[key]!;
      // 过滤 value 中的 "!'()*" 字符
      map[key] = value.toString().split('').where((c) => "!'()*".contains(c) == false).join('');
    }

    var query = map.keys.map((key) => "$key=${Uri.encodeQueryComponent(map[key]!)}").join("&");
    var wbiSign = md5.convert(utf8.encode("$query$mixinKey")).toString();
    queryParams["w_rid"] = wbiSign;
    return queryParams;
  }

  Future<BiliBiliDanmakuArgs> _discoverDanmaku(int realRoomId, {int maxAttempts = 4}) async {
    const baseUrl = "https://api.live.bilibili.com/xlive/web-room/v1/index/getDanmuInfo";
    final headers = await getHeader();
    Map<String, dynamic>? data;
    Object? lastError;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final signed = await getWbiSign('$baseUrl?id=$realRoomId&type=0', forceRefresh: attempt == 1 || attempt == 3);
        final response = await HttpClient.instance.getJson(baseUrl, queryParameters: signed, header: headers);
        final candidate = response['data'];
        if (response['code'] == 0 && candidate is Map && candidate['token']?.toString().isNotEmpty == true) {
          data = Map<String, dynamic>.from(candidate);
          break;
        }
        lastError = StateError('getDanmuInfo code=${response['code']}');
      } catch (error) {
        lastError = error;
      }
      if (attempt + 1 < maxAttempts) {
        await Future<void>.delayed(Duration(milliseconds: 180 * (attempt + 1)));
      }
    }
    if (data == null) throw StateError('Bilibili danmaku discovery failed: $lastError');

    // The generic gateway has stable public DNS while some ISP/mobile DNS
    // resolvers intermittently omit the regional comet records returned by
    // host_list. Try it first and retain the regional nodes as failovers.
    const officialFallback = 'wss://broadcastlv.chat.bilibili.com/sub';
    final serverUrls = <String>[officialFallback];
    for (final item in (data['host_list'] as List?) ?? const []) {
      final host = item?['host']?.toString().trim() ?? '';
      if (host.isEmpty) continue;
      final port = int.tryParse(item?['wss_port']?.toString() ?? '') ?? 443;
      final endpoint = 'wss://$host${port == 443 ? '' : ':$port'}/sub';
      if (!serverUrls.contains(endpoint)) serverUrls.add(endpoint);
    }
    return BiliBiliDanmakuArgs(
      roomId: realRoomId,
      // A remembered uid without its login cookie is not an authenticated
      // identity. Sending it in a guest auth packet makes the gateway close
      // the socket on some rooms; anonymous danmaku uses uid=0.
      uid: cookie.trim().isEmpty ? 0 : userId,
      token: data['token']?.toString() ?? '',
      serverUrls: serverUrls,
      buvid: buvid3,
      cookie: headers['cookie'] ?? cookie,
      headers: {
        'user-agent': headers['user-agent'] ?? kDefaultUserAgent,
        'origin': 'https://live.bilibili.com',
        'referer': 'https://live.bilibili.com/$realRoomId',
        if ((headers['cookie'] ?? '').isNotEmpty) 'cookie': headers['cookie'],
      },
      refresh: () => _discoverDanmaku(realRoomId),
    );
  }

  @override
  Future<LiveRoom> getRoomDetail({required String platform, required String roomId, bool light = false}) async {
    try {
      var roomInfo = await getRoomInfo(roomId: roomId);
      var realRoomId = roomInfo["room_info"]["room_id"].toString();
      BiliBiliDanmakuArgs danmakuArgs;
      if (light) {
        // 列表刷新：不请求弹幕服务器发现（getDanmuInfo）。给一份只需在真正
        // 连接弹幕时才会补全凭据的默认参数即可——进入房间时播放页会重新拉
        // 完整详情，这里的数据只用于卡片。
        final headers = await getHeader();
        danmakuArgs = BiliBiliDanmakuArgs(
          roomId: int.tryParse(realRoomId) ?? 0,
          uid: cookie.trim().isEmpty ? 0 : userId,
          token: '',
          serverUrls: const ['wss://broadcastlv.chat.bilibili.com/sub'],
          buvid: buvid3,
          cookie: headers['cookie'] ?? cookie,
          headers: {
            'user-agent': headers['user-agent'] ?? kDefaultUserAgent,
            'origin': 'https://live.bilibili.com',
            'referer': 'https://live.bilibili.com/$realRoomId',
            if ((headers['cookie'] ?? '').isNotEmpty) 'cookie': headers['cookie'],
          },
          refresh: () => _discoverDanmaku(int.tryParse(realRoomId) ?? 0),
        );
      } else {
        try {
          // Room entry must not wait through the whole chat retry chain.  A
          // single quick discovery gives playback priority; the websocket layer
          // then refreshes credentials with the full retry policy when needed.
          danmakuArgs = await _discoverDanmaku(int.tryParse(realRoomId) ?? 0, maxAttempts: 1);
        } catch (error) {
          debugPrint('Bilibili danmaku discovery failed: $error');
          final headers = await getHeader();
          danmakuArgs = BiliBiliDanmakuArgs(
            roomId: int.tryParse(realRoomId) ?? 0,
            uid: cookie.trim().isEmpty ? 0 : userId,
            token: '',
            serverUrls: const ['wss://broadcastlv.chat.bilibili.com/sub'],
            buvid: buvid3,
            cookie: headers['cookie'] ?? cookie,
            headers: {
              'user-agent': headers['user-agent'] ?? kDefaultUserAgent,
              'origin': 'https://live.bilibili.com',
              'referer': 'https://live.bilibili.com/$realRoomId',
              if ((headers['cookie'] ?? '').isNotEmpty) 'cookie': headers['cookie'],
            },
            refresh: () => _discoverDanmaku(int.tryParse(realRoomId) ?? 0),
          );
        }
      }
      // 直播开播时间：room_init 接口（简单稳定，getInfoByRoom 可能被风控）。
      // 必须校验 code：风控时返回 code=-352 的 JSON（data 为 null），
      // 不校验会把开播时间静默置空并随刷新持久化，导致角标消失。
      var biliLiveTime = 0;
      try {
        final roomInit = await HttpClient.instance.getJson(
          "https://api.live.bilibili.com/room/v1/Room/room_init",
          queryParameters: {"id": roomId},
          header: await getHeader(),
        );
        if ((asT<int?>(roomInit["code"]) ?? -1) == 0) {
          biliLiveTime = asT<int?>(roomInit["data"]?["live_time"]) ?? 0;
        }
      } catch (_) {}
      // 粉丝数：getInfoByRoom 的 anchor_info.relation_info.attention（单数）。
      // 注意复数 attentions 是搜索接口 live_room 的字段名，本接口没有，
      // 曾因取错字段名导致该行长期静默缺失。relation_info 偶尔会随
      // 风控缺失，此时退回房间页 HTML 里的同一字段（网页抓取兜底）。
      // 列表刷新（light）不抓房间页：卡片不展示粉丝数。
      var followers = parseFollowersFromRoomInfo(roomInfo);
      if (!light && (followers.isEmpty || followers == '0')) {
        followers = await _fetchFollowersFromRoomPage(realRoomId) ?? followers;
      }
      return LiveRoom(
        roomId: roomId,
        title: roomInfo["room_info"]["title"].toString(),
        cover: roomInfo["room_info"]["cover"].toString(),
        nick: roomInfo["anchor_info"]["base_info"]["uname"].toString(),
        avatar: "${roomInfo["anchor_info"]["base_info"]["face"]}@100w.jpg",
        watching: roomInfo["room_info"]["online"].toString(),
        popularity: roomInfo["room_info"]["online"].toString(),
        audienceMetricType: AudienceMetricType.popularity,
        area: roomInfo['room_info']?['area_name'] ?? '',
        status: (asT<int?>(roomInfo["room_info"]["live_status"]) ?? 0) == 1,
        liveStatus: (asT<int?>(roomInfo["room_info"]["live_status"]) ?? 0) == 1 ? LiveStatus.live : LiveStatus.offline,
        liveStartTime: biliLiveTime > 0 ? biliLiveTime * 1000 : null,
        link: "https://live.bilibili.com/$roomId",
        introduction: roomInfo["room_info"]["description"].toString(),
        notice: "",
        // 粉丝数：getInfoByRoom 的 anchor_info.relation_info.attention
        followers: followers,
        platform: Sites.bilibiliSite,
        danmakuData: danmakuArgs,
      );
    } catch (e) {
      if (Get.isRegistered<PlayerController>()) {
        final PlayerController playerController = Get.find<PlayerController>();
        final currentRoom = playerController.currentRoom;
        // 只有请求的就是正在播放的那个房间、且不是列表轻量刷新时，才能复用
        // 它的卡片数据。原实现两个条件都不看：关注列表批量刷新时任一房间
        // 请求失败，都会把「正在播放的房间」当成结果返回，列表按 roomId 匹配
        // 后就把那个房间的状态覆盖成离线——表现就是「刷新完提示完毕，但
        // 正在播的直播间被显示成未开播」。
        // light（列表刷新）一律返回空对象：调用方靠 hasUsableCardData 跳过，
        // 保留上一次的状态，不会因为一次接口抖动就把房间判成下播。
        if (!light && currentRoom != null && currentRoom.roomId == roomId && currentRoom.platform == platform) {
          return currentRoom.getLiveRoomWithError();
        }
      }
      return LiveRoom(roomId: roomId, platform: platform).getLiveRoomWithError();
    }
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.bilibili.com/x/web-interface/search/type?context=&search_type=live&cover_type=user_cover",
      queryParameters: {
        "order": "",
        "keyword": keyword,
        "category_id": "",
        "__refresh__": "",
        "_extra": "",
        "highlight": 0,
        "single_column": 0,
        "page": page,
      },
      header: await getHeader(),
    );

    var items = <LiveRoom>[];
    var queryList = result["data"]["result"]["live_room"] ?? [];
    for (var item in queryList ?? []) {
      var title = item["title"].toString();
      //移除title中的<em></em>标签
      title = title.replaceAll(RegExp(r"<.*?em.*?>"), "");
      var roomItem = LiveRoom(
        roomId: item["roomid"].toString(),
        title: title,
        cover: "https:${item["cover"]}@400w.jpg",
        nick: item["uname"].toString(),
        watching: item["online"].toString(),
        popularity: item["online"].toString(),
        followers: item["attentions"]?.toString() ?? '',
        audienceMetricType: AudienceMetricType.popularity,
        liveStatus: (asT<int?>(item["live_status"]) ?? 0) == 1 ? LiveStatus.live : LiveStatus.offline,
        area: item["cate_name"].toString(),
        status: (asT<int?>(item["live_status"]) ?? 0) == 1,
        avatar: "https:${item["uface"]}@400w.jpg",
        platform: Sites.bilibiliSite,
      );
      items.add(roomItem);
    }
    return items;
  }

  @override
  Future<List<LiveAnchorItem>> searchAnchors(String keyword, {int page = 1, int pageSize = 30}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.bilibili.com/x/web-interface/search/type?context=&search_type=live_user&cover_type=user_cover",
      queryParameters: {
        "order": "",
        "keyword": keyword,
        "category_id": "",
        "__refresh__": "",
        "_extra": "",
        "highlight": 0,
        "single_column": 0,
        "page": page,
      },
      header: await getHeader(),
    );

    var items = <LiveAnchorItem>[];
    for (var item in result["data"]["result"] ?? []) {
      var uname = item["uname"].toString();
      //移除title中的<em></em>标签
      uname = uname.replaceAll(RegExp(r"<.*?em.*?>"), "");
      var anchorItem = LiveAnchorItem(
        roomId: item["roomid"].toString(),
        avatar: "https:${item["uface"]}@400w.jpg",
        userName: uname,
        liveStatus: item["is_live"],
      );
      items.add(anchorItem);
    }
    return items;
  }

  @override
  Future<bool> getLiveStatus({required String platform, required String roomId}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/room/v1/Room/get_info",
      queryParameters: {"room_id": roomId},
      header: await getHeader(),
    );
    return (asT<int?>(result["data"]["live_status"]) ?? 0) == 1;
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({required String roomId}) async {
    var result = await HttpClient.instance.getJson(
      "https://api.live.bilibili.com/av/v1/SuperChat/getMessageList",
      queryParameters: {"room_id": roomId},
      header: await getHeader(),
    );
    List<LiveSuperChatMessage> ls = [];
    for (var item in result["data"]?["list"] ?? []) {
      var message = LiveSuperChatMessage(
        id: (item["id"] as num?)?.toInt() ?? 0,
        backgroundBottomColor: item["background_bottom_color"].toString(),
        backgroundColor: item["background_color"].toString(),
        endTime: DateTime.fromMillisecondsSinceEpoch(item["end_time"] * 1000),
        face: "${item["user_info"]["face"]}@200w.jpg",
        message: item["message"].toString(),
        price: item["price"],
        startTime: DateTime.fromMillisecondsSinceEpoch(item["start_time"] * 1000),
        userName: item["user_info"]["uname"].toString(),
      );
      ls.add(message);
    }
    return ls;
  }

  @override
  Future<(bool, String)> sendDanmaku({required String roomId, required String message}) async {
    try {
      final csrf = RegExp(r'bili_jct=([^;]+)').firstMatch(cookie)?.group(1) ?? '';
      if (csrf.isEmpty) {
        return (false, '请先在设置中登录B站账号');
      }
      const sendUrl = "https://api.live.bilibili.com/msg/send";
      final queryParams = await getWbiSign("$sendUrl?web_location=444.8");
      final result = await HttpClient.instance.postJson(
        sendUrl,
        queryParameters: queryParams,
        header: await getHeader(),
        data: {
          'bubble': 0,
          'msg': message,
          'color': 16777215,
          'mode': 1,
          'room_type': 0,
          'jumpfrom': 0,
          'reply_mid': 0,
          'reply_attr': 0,
          'replay_dmid': '',
          'statistics': '{"appId":100,"platform":5}',
          'reply_type': 0,
          'reply_uname': '',
          'fontsize': 25,
          'rnd': DateTime.now().millisecondsSinceEpoch ~/ 1000,
          'roomid': roomId,
          'csrf': csrf,
          'csrf_token': csrf,
        },
        formUrlEncoded: true,
      );
      if (result["code"] == 0) {
        return (true, '发送成功');
      }
      return (false, result["message"]?.toString() ?? '发送失败（code=${result["code"]}）');
    } catch (e) {
      return (false, '发送失败：$e');
    }
  }

  Future<Map> getBuvid() async {
    try {
      if (cookie.contains("buvid3")) {
        return {
          "b_3": RegExp(r"buvid3=(.*?);").firstMatch(cookie)?.group(1) ?? "",
          "b_4": RegExp(r"buvid4=(.*?);").firstMatch(cookie)?.group(1) ?? "",
        };
      }

      var result = await HttpClient.instance.getJson(
        "https://api.bilibili.com/x/frontend/finger/spi",
        queryParameters: {},
        header: {"user-agent": kDefaultUserAgent, "referer": kDefaultReferer, "cookie": cookie},
      );
      return result["data"];
    } catch (e) {
      return {"b_3": "", "b_4": ""};
    }
  }

  Future<String> getAccessId() async {
    if (accessId.isNotEmpty) {
      return accessId;
    }

    // 获取 access_id
    var resp = await HttpClient.instance.getText(
      "https://live.bilibili.com/lol",
      queryParameters: {},
      header: await getHeader(),
    );
    var id = RegExp(r'"access_id":"(.*?)"').firstMatch(resp)?.group(1)?.replaceAll("\\", "");
    accessId = id ?? "";
    return accessId;
  }
}

/// B站取流失败：把接口 code/message 带出来，便于日志区分「风控」「房间不存在」
/// 「签名失效」与真正的网络问题，而不是统一报「读取视频信息失败」。
class BiliPlayApiException implements Exception {
  BiliPlayApiException(this.message);

  final String message;

  @override
  String toString() => 'BiliPlayApiException: $message';
}

/// 平台**主动**不下发流的原因（换参数 / 换签名 / 换档位都不会有用）。
enum BiliRoomRestriction {
  /// 付费 / 会员专属直播间：`all_special_types` 含 1，非大会员恒无 playurl。
  paid,

  /// 直播间已被封禁（`is_locked`）。
  locked,

  /// 需要房间密码（`encrypted` 且未 `pwd_verified`）。
  needPassword,

  /// 轮播中（`live_status == 2`），不是实时直播流。
  carousel,

  /// 未开播。
  offline,
}

/// 平台拒绝下发流。UI 层据此给出真实原因，而不是笼统的「读取视频信息失败」。
class BiliRoomRestrictedException implements Exception {
  BiliRoomRestrictedException(this.restriction);

  final BiliRoomRestriction restriction;

  @override
  String toString() => 'BiliRoomRestrictedException: ${restriction.name}';
}
