import 'dart:convert';
import 'dart:math' as math;

import 'package:pure_live/common/index.dart';
import 'package:pure_live/model/live_category.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:pure_live/model/live_anchor_item.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/model/live_play_quality.dart';
import 'package:pure_live/core/interface/live_site.dart';
import 'package:pure_live/core/common/convert_helper.dart';
import 'package:pure_live/core/danmaku/douyin_danmaku.dart';
import 'package:pure_live/core/site/douyin/douyin_search.dart';
import 'package:pure_live/core/site/douyin/douyin_guest_ttwid.dart';
import 'package:pure_live/core/interface/live_danmaku.dart';
import 'package:pure_live/core/utils/douyin/douyin_utils.dart';
import 'package:pure_live/core/utils/douyin/douyin_request_params.dart';

class DouyinSite implements LiveSite {
  @override
  String id = Sites.douyinSite;

  @override
  String name = "抖音直播";

  @override
  LiveDanmaku getDanmaku() => DouyinDanmaku();

  /// UA 与 query 的 browser_name=Edge、a-bogus 签名共用同一常量——
  /// 此前请求头 QQBrowser / query Edge / 签名 Edge 三处指纹互相矛盾，
  /// 统一为 Edge 125 与官方网页口径一致（对齐上游/June 的单常量做法）。
  static const String kDefaultUserAgent = DouyinRequestParams.kDefaultUserAgent;

  static const String kDefaultReferer = "https://live.douyin.com";

  static const String kDefaultAuthority = "live.douyin.com";

  /// 用户设置的 cookie
  static String cookie = "";
  static Future<String>? _anonymousCookieRequest;
  /// [cookie] 是否为游客凭证（未登录时自动获取，会过期轮换）。
  static bool _cookieIsAnonymous = false;
  static DateTime? _anonymousCookieFetchedAt;
  static DateTime? _anonymousCookieFailedAt;
  static DateTime? _lastForcedRefreshAt;
  /// 游客凭证的轮换周期；换新失败时旧凭证先顶一会儿，避免每个请求都去撞注册接口。
  static const Duration _anonymousCookieTtl = Duration(hours: 6);
  static const Duration _anonymousCookieRetryDelay = Duration(minutes: 1);

  static bool get _anonymousCookieUsable {
    if (!_cookieIsAnonymous) return false;
    final now = DateTime.now();
    final fetchedAt = _anonymousCookieFetchedAt;
    if (fetchedAt != null && now.difference(fetchedAt) < _anonymousCookieTtl) return true;
    final failedAt = _anonymousCookieFailedAt;
    return failedAt != null && now.difference(failedAt) < _anonymousCookieRetryDelay;
  }

  /// 游客凭证疑似失效（接口报错）时调用：作废缓存，下一次请求前换新的。
  /// 接口整体故障时每个失败请求都会走到这里，一分钟内只强制换一次。
  static void invalidateAnonymousCookie() {
    if (!_cookieIsAnonymous) return;
    final now = DateTime.now();
    final last = _lastForcedRefreshAt;
    if (last != null && now.difference(last) < _anonymousCookieRetryDelay) return;
    _lastForcedRefreshAt = now;
    _anonymousCookieFetchedAt = null;
    _anonymousCookieFailedAt = null;
    DouyinGuestTtwid.invalidate();
  }

  Map<String, dynamic> headers = {
    "Authority": kDefaultAuthority,
    "Referer": kDefaultReferer,
    "User-Agent": kDefaultUserAgent,
  };

  Future<Map<String, dynamic>> getRequestHeaders() async {
    try {
      final configuredCookie = SettingsService.to.cookieManager.douyinCookie.v;
      if (configuredCookie.isNotEmpty) {
        // 登录态以设置里的为准：用户可能在不重启 App 的情况下更新过 cookie，
        // 静态缓存不能一直沿用旧值。
        cookie = configuredCookie;
        _cookieIsAnonymous = false;
      } else if (_anonymousCookieUsable) {
        return {...headers, "cookie": cookie};
      } else {
        final hadAnonymous = _cookieIsAnonymous;
        if (!hadAnonymous) cookie = "";
        final anonymousCookie = await (_anonymousCookieRequest ??= _fetchAnonymousCookie());
        _anonymousCookieRequest = null;
        if (anonymousCookie.isNotEmpty) {
          cookie = anonymousCookie;
          _cookieIsAnonymous = true;
          _anonymousCookieFetchedAt = DateTime.now();
          _anonymousCookieFailedAt = null;
        } else if (hadAnonymous) {
          _anonymousCookieFailedAt = DateTime.now();
        }
      }
      if (cookie.isNotEmpty) {
        return {...headers, "cookie": cookie};
      }
      return Map<String, dynamic>.from(headers);
    } catch (e) {
      _anonymousCookieRequest = null;
      CoreLog.error(e);
      if (_cookieIsAnonymous) _anonymousCookieFailedAt = DateTime.now();
      return cookie.isNotEmpty ? {...headers, "cookie": cookie} : Map<String, dynamic>.from(headers);
    }
  }

  /// 取游客 cookie：优先 ttwid 注册接口（不依赖页面结构），失败再从直播首页的
  /// Set-Cookie 里收集。
  Future<String> _fetchAnonymousCookie() async {
    final ttwid = await DouyinGuestTtwid.get(forceRefresh: true);
    if (ttwid != null && ttwid.isNotEmpty) return ttwid;
    return _fetchAnonymousCookieFromPage();
  }

  Future<String> _fetchAnonymousCookieFromPage() async {
    final response = await HttpClient.instance.get(
      'https://live.douyin.com/',
      queryParameters: const {'from_nav': '1'},
      header: headers,
    );
    final setCookieValues = response.headers.map['set-cookie'] ?? const <String>[];
    final pairs = <String>[];
    for (final value in setCookieValues) {
      final pair = value.split(';').first.trim();
      if (pair.startsWith('ttwid=') || pair.startsWith('UIFID_TEMP=') || pair.startsWith('msToken=')) {
        pairs.add(pair);
      }
    }
    return pairs.join('; ');
  }

  Future<Map<String, dynamic>> getUserInfoByCookie(String cookie) async {
    try {
      final url = "https://live.douyin.com/webcast/user/me/";
      final result = await HttpClient.instance.getJson(
        url,
        queryParameters: {"aid": DouyinRequestParams.aidValue},
        header: {
          "user-agent": DouyinRequestParams.kDefaultUserAgent,
          'accept': 'application/json, text/plain, */*',
          'accept-language': 'zh-CN,zh;q=0.9,en;q=0.8',
          "Cookie": cookie,
        },
      );
      if (result is Map<String, dynamic>) {
        final data = result["data"];
        if (data is Map<String, dynamic>) {
          return data;
        }
      }
      return {};
    } catch (e) {
      CoreLog.error(e);
    }
    return {};
  }

  String extractCategoryDataJson(String source) {
    final startPattern = r'{\"pathname\":\"/\",\"categoryData\":';
    int startIndex = source.indexOf(startPattern);
    if (startIndex == -1) return '';
    int openBraces = 0;
    bool foundFirstBrace = false;
    for (int i = startIndex; i < source.length; i++) {
      if (source[i] == '{') {
        openBraces++;
        foundFirstBrace = true;
      } else if (source[i] == '}') {
        openBraces--;
      }
      if (foundFirstBrace && openBraces == 0) {
        String rawData = source.substring(startIndex, i + 1);
        return rawData.replaceAll('\\"', '"').replaceAll(r'\\', r'\');
      }
    }
    return '';
  }

  @override
  Future<List<LiveCategory>> getCategores(int page, int pageSize) async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/",
      queryParameters: {"from_nav": "1"},
      header: await getRequestHeaders(),
    );

    String extracted = extractCategoryDataJson(result);
    var renderDataJson = json.decode(extracted);
    var data = renderDataJson["categoryData"];
    for (var item in data) {
      List<LiveArea> subs = [];
      var id = '${item["partition"]["id_str"]},${item["partition"]["type"]}';
      for (var subItem in item["sub_partition"]) {
        var subCategory = LiveArea(
          areaId: '${subItem["partition"]["id_str"]},${subItem["partition"]["type"]}',
          typeName: item["partition"]["title"] ?? '',
          areaType: id,
          areaName: subItem["partition"]["title"] ?? '',
          areaPic: "",
          platform: Sites.douyinSite,
        );
        subs.add(subCategory);
      }

      var category = LiveCategory(children: subs, id: id, name: asT<String?>(item["partition"]["title"]) ?? "");
      subs.insert(
        0,
        LiveArea(
          areaId: category.id,
          typeName: category.name,
          areaType: category.id,
          areaPic: "",
          areaName: category.name,
          platform: Sites.douyinSite,
        ),
      );
      categories.add(category);
    }
    return categories;
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    var ids = category.areaId?.split(',');
    var partitionId = ids?[0];
    var partitionType = ids?[1];

    String serverUrl = "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "language": "zh-CN",
        "enter_from": "link_share",
        "cookie_enabled": "true",
        "screen_width": "1980",
        "screen_height": "1080",
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        "browser_online": "true",
        "count": '15',
        "offset": ((page - 1) * 15).toString(),
        "partition": partitionId,
        "partition_type": partitionType,
        "req_from": '2',
      },
    );
    var requestUrl = DouyinUtils.signFullUrl(uri.toString());
    var result = await HttpClient.instance.getJson(requestUrl, header: await getRequestHeaders());
    var items = <LiveRoom>[];
    for (var item in result["data"]["data"]) {
      var roomItem = LiveRoom(
        roomId: item["web_rid"],
        title: item["room"]["title"].toString(),
        cover: item["room"]["cover"]["url_list"][0].toString(),
        nick: item["room"]["owner"]["nickname"].toString(),
        liveStatus: LiveStatus.live,
        avatar: item["room"]["owner"]["avatar_thumb"]["url_list"][0].toString(),
        status: true,
        platform: Sites.douyinSite,
        area: item['tag_name'].toString(),
        watching: item["room"]?["room_view_stats"]?["display_value"].toString() ?? '',
        totalViewers: item["room"]?["room_view_stats"]?["display_value"].toString() ?? '',
        onlineViewers: _douyinOnlineViewers(item["room"]),
        audienceMetricType: AudienceMetricType.totalViewers,
      );
      items.add(roomItem);
    }
    return items;
  }

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async {
    try {
      String serverUrl = "https://live.douyin.com/webcast/web/partition/detail/room/v2/";
      var uri = Uri.parse(serverUrl).replace(
        scheme: "https",
        port: 443,
        queryParameters: {
          "aid": '6383',
          "app_name": "douyin_web",
          "live_id": '1',
          "device_platform": "web",
          "language": "zh-CN",
          "enter_from": "link_share",
          "cookie_enabled": "true",
          "screen_width": "1980",
          "screen_height": "1080",
          "browser_language": "zh-CN",
          "browser_platform": "Win32",
          "browser_name": "Edge",
          "browser_version": "125.0.0.0",
          "browser_online": "true",
          "count": '20',
          "offset": ((page - 1) * 20).toString(),
          "partition": '720',
          "partition_type": '1',
          "req_from": '2',
        },
      );
      var requestUrl = DouyinUtils.signFullUrl(uri.toString());
      var result = await HttpClient.instance.getJson(requestUrl, header: await getRequestHeaders());
      var items = <LiveRoom>[];
      for (var item in result["data"]["data"]) {
        var roomItem = LiveRoom(
          roomId: item["web_rid"],
          title: item["room"]["title"].toString(),
          cover: item["room"]["cover"]["url_list"][0].toString(),
          nick: item["room"]["owner"]["nickname"].toString(),
          platform: Sites.douyinSite,
          area: item["tag_name"] ?? '热门推荐',
          avatar: item["room"]["owner"]["avatar_thumb"]["url_list"][0].toString(),
          watching: item["room"]?["room_view_stats"]?["display_value"].toString() ?? '',
          totalViewers: item["room"]?["room_view_stats"]?["display_value"].toString() ?? '',
          onlineViewers: _douyinOnlineViewers(item["room"]),
          audienceMetricType: AudienceMetricType.totalViewers,
          liveStatus: LiveStatus.live,
        );
        items.add(roomItem);
      }
      return items;
    } catch (e) {
      throw Exception(e.toString());
    }
  }

  @override
  Future<LiveRoom> getRoomDetail({required String platform, required String roomId, bool light = false}) async {
    if (roomId.length <= 16) {
      return await getRoomDetailByWebRid(roomId, light: light);
    }
    return await getRoomDetailByRoomId(roomId, light: light);
  }

  Future<LiveRoom> getRoomDetailByRoomId(String roomId, {bool light = false}) async {
    // 读取房间信息
    var roomData = await _getRoomDataByRoomId(roomId);

    // 通过房间信息获取WebRid
    var webRid = roomData["data"]["room"]["owner"]["web_rid"].toString();

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
    var userUniqueId = generateRandomNumber(12).toString();

    var room = roomData["data"]["room"];
    var owner = room["owner"];

    var status = asT<int?>(room["status"]) ?? 0;

    // roomId是一次性的，用户每次重新开播都会生成一个新的roomId
    // 所以如果roomId对应的直播间状态不是直播中，就通过webRid获取直播间信息
    if (status == 4) {
      var result = await getRoomDetailByWebRid(webRid, light: light);
      return result;
    }

    var roomStatus = status == 2;
    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    // 抖音开播时间为 create_time（秒级时间戳）
    final douyinStartTime = room["create_time"] is num
        ? (room["create_time"] as num).toInt()
        : int.tryParse(room["create_time"]?.toString() ?? '') ?? 0;

    return LiveRoom(
      roomId: webRid,
      title: room["title"].toString(),
      cover: roomStatus ? room["cover"]["url_list"][0].toString() : "",
      nick: owner["nickname"].toString(),
      avatar: owner["avatar_thumb"]["url_list"][0].toString(),
      watching: roomStatus ? room["room_view_stats"]["display_value"].toString() : "",
      totalViewers: roomStatus ? room["room_view_stats"]["display_value"].toString() : '',
      onlineViewers: roomStatus ? _douyinOnlineViewers(room) : '',
      audienceMetricType: AudienceMetricType.totalViewers,
      status: roomStatus,
      link: "https://live.douyin.com/$webRid",
      platform: Sites.douyinSite,
      area: '',
      liveStatus: roomStatus ? LiveStatus.live : LiveStatus.offline,
      liveStartTime: roomStatus && douyinStartTime > 0 ? douyinStartTime * 1000 : null,
      introduction: owner["signature"].toString(),
      notice: "",
      // 粉丝数：reflow/info 的 data.room.owner.follow_info（同一份响应，零额外请求）
      followers: parseFollowersFromOwner(owner),
      danmakuData: DouyinDanmakuArgs(webRid: webRid, roomId: roomId, userId: userUniqueId, cookie: headers["cookie"]),
      data: room["stream_url"],
    );
  }

  /// 通过WebRid获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoom> getRoomDetailByWebRid(String webRid, {bool light = false}) async {
    try {
      var result = await _getRoomDetailByWebRidApi(webRid, light: light);
      return result;
    } catch (e) {
      CoreLog.error(e);
    }
    if (_cookieIsAnonymous) {
      // 游客凭证可能已过期：换新的再试一次接口，仍失败才退回解析网页。
      invalidateAnonymousCookie();
      try {
        return await _getRoomDetailByWebRidApi(webRid, light: light);
      } catch (e) {
        CoreLog.error(e);
      }
    }
    return await _getRoomDetailByWebRidHtml(webRid);
  }

  /// 通过WebRid访问直播间API，从API中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  Future<LiveRoom> _getRoomDetailByWebRidApi(String webRid, {bool light = false}) async {
    // 读取房间信息
    var data = await _getRoomDataByApi(webRid);

    var roomData = data["data"][0];
    var userData = data["user"];
    var roomId = roomData["id_str"].toString();

    // 读取用户唯一ID，用于弹幕连接
    // 似乎这个参数不是必须的，先随机生成一个
    //var userUniqueId = await _getUserUniqueId(webRid);
    var userUniqueId = generateRandomNumber(12).toString();

    var owner = roomData["owner"];

    var roomStatus = (asT<int?>(roomData["status"]) ?? 0) == 2;

    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    // 抖音开播时间为 create_time（秒级时间戳）
    final douyinStartTime = roomData["create_time"] is num
        ? (roomData["create_time"] as num).toInt()
        : int.tryParse(roomData["create_time"]?.toString() ?? '') ?? 0;

    // web enter 接口的 follow_info 只有关注状态、没有粉丝数，房间页 HTML 的
    // room 对象又没有 create_time（实测），两者都缺的这两项统一从 reflow/info
    // 补一次（同一个请求，不额外增加开销）。列表刷新（light）时卡片不显示粉丝
    // 数，只要 enter 已带 create_time（角标要用）就不必再补这次请求。
    final extra = (light && douyinStartTime > 0)
        ? (followers: '', startTimeSec: 0)
        : await _fetchRoomExtra(roomId);
    // 开播时间：enter 自带 create_time 时优先用它，缺失时用 reflow 的
    final startTimeSec = douyinStartTime > 0 ? douyinStartTime : extra.startTimeSec;

    return LiveRoom(
      roomId: webRid,
      title: roomData["title"].toString(),
      cover: roomStatus ? roomData["cover"]["url_list"][0].toString() : "",
      nick: roomStatus ? owner["nickname"].toString() : userData["nickname"].toString(),
      avatar: roomStatus
          ? owner["avatar_thumb"]["url_list"][0].toString()
          : userData["avatar_thumb"]["url_list"][0].toString(),
      watching: roomStatus ? roomData["room_view_stats"]["display_value"].toString() : "",
      totalViewers: roomStatus ? roomData["room_view_stats"]["display_value"].toString() : '',
      onlineViewers: roomStatus ? _douyinOnlineViewers(roomData) : '',
      audienceMetricType: AudienceMetricType.totalViewers,
      status: roomStatus,
      liveStatus: roomStatus ? LiveStatus.live : LiveStatus.offline,
      liveStartTime: roomStatus && startTimeSec > 0 ? startTimeSec * 1000 : null,
      link: "https://live.douyin.com/$webRid",
      platform: Sites.douyinSite,
      area: '',
      introduction: owner?["signature"]?.toString() ?? "",
      notice: "",
      followers: extra.followers,
      danmakuData: DouyinDanmakuArgs(webRid: webRid, roomId: roomId, userId: userUniqueId, cookie: headers["cookie"]),
      data: roomStatus ? roomData["stream_url"] : {},
    );
  }

  /// 从 reflow/info（App 接口）取网页与 enter 接口都拿不到的两项：
  /// 主播粉丝数（`owner.follow_info`）与本次开播时间（`create_time`，秒级）。
  /// 房间页 HTML 的 room 对象没有 create_time，web enter 的 follow_info
  /// 只有关注状态，只有这个接口两样都有，且匿名可访问。
  Future<({String followers, int startTimeSec})> _fetchRoomExtra(String roomId) async {
    if (roomId.isEmpty) return (followers: '', startTimeSec: 0);
    try {
      final roomData = await _getRoomDataByRoomId(roomId);
      final room = roomData["data"]?["room"];
      return (
        followers: parseFollowersFromOwner(room?["owner"]),
        startTimeSec: asT<int?>(room?["create_time"]) ?? 0,
      );
    } catch (e) {
      CoreLog.error(e);
      return (followers: '', startTimeSec: 0);
    }
  }

  /// 从 owner.follow_info 取主播粉丝数。
  static String parseFollowersFromOwner(dynamic owner) {
    if (owner is! Map) return '';
    final followInfo = owner["follow_info"];
    if (followInfo is! Map) return '';
    // 数字字段优先：follower_count_str 有时是"515.6万"这类展示串，
    // 统一交给展示层的 readableCount 格式化，各平台口径才一致。
    final value = followInfo["follower_count"] ?? followInfo["follower_count_str"];
    final text = value?.toString() ?? '';
    return text == '0' ? '' : text;
  }

  /// 通过WebRid访问直播间网页，从网页HTML中获取直播间信息
  /// - [webRid] 直播间RID
  /// - 返回直播间信息
  /// 通过WebRid访问直播间网页，从网页HTML中获取直播间信息。
  /// 房间页里既没有粉丝数也没有 create_time，所以这里不分轻量/完整：
  /// 无论如何都要补一次 reflow（否则角标与粉丝行都会缺）。
  Future<LiveRoom> _getRoomDetailByWebRidHtml(String roomId) async {
    var detail = await _getRoomDataByHtml(roomId);
    var webRid = roomId;

    var realRoomId = detail["roomStore"]["roomInfo"]["room"]["id_str"].toString();
    var userUniqueId = detail["userStore"]["odin"]["user_unique_id"].toString();
    var roomInfo = detail["roomStore"]["roomInfo"]["room"];
    var owner = roomInfo["owner"];
    var anchor = detail["roomStore"]["roomInfo"]["anchor"];
    var roomStatus = (asT<int?>(roomInfo["status"]) ?? 0) == 2;

    // 主要是为了获取cookie,用于弹幕websocket连接
    var headers = await getRequestHeaders();

    // 抖音开播时间为 create_time（秒级时间戳）
    final douyinStartTime = roomInfo["create_time"] is num
        ? (roomInfo["create_time"] as num).toInt()
        : int.tryParse(roomInfo["create_time"]?.toString() ?? '') ?? 0;

    // 房间页 HTML 里既没有主播粉丝数、也没有 create_time（实测 room 对象只有
    // 标题/状态等字段），统一从 reflow/info 兜底取回，否则角标与粉丝行都不显示。
    final extra = await _fetchRoomExtra(realRoomId);
    final startTimeSec = douyinStartTime > 0 ? douyinStartTime : extra.startTimeSec;

    return LiveRoom(
      roomId: roomId,
      title: roomInfo["title"].toString(),
      cover: roomStatus ? roomInfo["cover"]["url_list"][0].toString() : "",
      nick: roomStatus ? owner["nickname"].toString() : anchor["nickname"].toString(),
      avatar: roomStatus
          ? owner["avatar_thumb"]["url_list"][0].toString()
          : anchor["avatar_thumb"]["url_list"][0].toString(),
      watching: roomInfo?["room_view_stats"]?["display_value"].toString() ?? '',
      totalViewers: roomInfo?["room_view_stats"]?["display_value"].toString() ?? '',
      onlineViewers: _douyinOnlineViewers(roomInfo),
      audienceMetricType: AudienceMetricType.totalViewers,
      liveStatus: roomStatus ? LiveStatus.live : LiveStatus.offline,
      liveStartTime: roomStatus && startTimeSec > 0 ? startTimeSec * 1000 : null,
      link: "https://live.douyin.com/$webRid",
      area: '',
      status: roomStatus,
      platform: Sites.douyinSite,
      introduction: roomInfo["title"].toString(),
      notice: "",
      followers: extra.followers,
      danmakuData: DouyinDanmakuArgs(
        webRid: webRid,
        roomId: realRoomId,
        userId: userUniqueId,
        cookie: headers["cookie"],
      ),
      data: roomStatus ? roomInfo["stream_url"] : {},
    );
  }

  /// 读取用户的唯一ID
  /// - [webRid] 直播间RID
  // ignore: unused_element
  Future<String> _getUserUniqueId(String webRid) async {
    try {
      var webInfo = await _getRoomDataByHtml(webRid);
      return webInfo["userStore"]["odin"]["user_unique_id"].toString();
    } catch (e) {
      return generateRandomNumber(12).toString();
    }
  }

  /// 进入直播间前需要先获取cookie
  /// - [webRid] 直播间RID
  Future<String> _getWebCookie(String webRid) async {
    var headResp = await HttpClient.instance.head("https://live.douyin.com/$webRid", header: headers);
    var dyCookie = "";
    headResp.headers["set-cookie"]?.forEach((element) {
      var cookie = element.split(";")[0];
      if (cookie.contains("ttwid")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("__ac_nonce")) {
        dyCookie += "$cookie;";
      }
      if (cookie.contains("msToken")) {
        dyCookie += "$cookie;";
      }
    });
    return dyCookie;
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByHtml(String webRid) async {
    var dyCookie = await _getWebCookie(webRid);
    if (!dyCookie.contains('ttwid')) {
      // 房间页的 HEAD 没下发 cookie（请求频繁时会出现）时，改用注册接口拿到的游客凭证：
      // 完全不带 cookie 请求只会拿到「验证码中间页」。
      await getRequestHeaders();
      if (cookie.contains('ttwid=')) dyCookie = cookie;
    }
    var result = await HttpClient.instance.getText(
      "https://live.douyin.com/$webRid",
      queryParameters: {},
      header: {
        "Authority": kDefaultAuthority,
        "Referer": kDefaultReferer,
        "Cookie": dyCookie,
        "User-Agent": kDefaultUserAgent,
      },
    );

    final state = extractRoomStateFromHtml(result);
    if (state == null) {
      final captcha = result.contains('验证码中间页');
      throw Exception('douyin room page has no state data${captcha ? ' (captcha page)' : ''}');
    }
    return state;
  }

  /// 从房间页 HTML 里取出状态数据（roomStore / userStore 所在的对象）。
  ///
  /// 页面有两种形态（2026-12 实测为后者）：
  /// - 旧版：`{\"state\":{\"appStore\":...` 这段转义文本；
  /// - 现行版：数据塞在 `self.__pace_f.push([1,"…"])` 的脚本字符串里，转义后的键名是
  ///   `initialState`，下面才是 appStore / roomStore / userStore。
  /// 验证码中间页等没有状态数据的页面返回 null。
  @visibleForTesting
  static Map? extractRoomStateFromHtml(String html) {
    // 结尾的 `\n` 是脚本字符串里的字面量转义；兼容成真实换行的页面。
    final legacy = RegExp(r'\{\\"state\\":\{\\"appStore.*?\](?:\\n|\n)').firstMatch(html)?.group(0) ?? "";
    if (legacy.isNotEmpty) {
      // 结尾是 `]` 加字面量 `\n`（脚本字符串里的转义换行）；顺带兼容只带 `]` 的情况。
      var str = legacy.trim();
      final tail = RegExp(r'\](?:\\n)?$').firstMatch(str);
      if (tail != null) str = str.substring(0, tail.start);
      try {
        final state = (json.decode(str.replaceAll('\\"', '"').replaceAll(r"\\", r"\")) as Map)["state"];
        if (state is Map) return state;
      } catch (_) {
        // 旧形态解析失败时继续按现行形态找
      }
    }

    const escapedMarker = '\\"initialState\\":{';
    const marker = '"initialState":{';
    const push = 'self.__pace_f.push(';
    var index = html.indexOf(escapedMarker);
    while (index >= 0) {
      final chunkStart = html.lastIndexOf(push, index);
      final literalStart = chunkStart < 0 ? -1 : html.indexOf('"', chunkStart + push.length);
      if (literalStart < 0 || literalStart > index) return null;
      final literalEnd = _findJsStringEnd(html, literalStart + 1);
      if (literalEnd < 0) return null;

      final decoded = _unescapeJsString(html.substring(literalStart + 1, literalEnd));
      final objectStart = decoded.indexOf(marker);
      if (objectStart >= 0) {
        final open = objectStart + marker.length - 1;
        final close = _matchJsonObjectEnd(decoded, open);
        if (close >= 0) {
          try {
            final state = json.decode(decoded.substring(open, close + 1));
            if (state is Map) return state;
          } catch (_) {
            // 这一段不是完整 JSON（流式分片未到齐），继续找下一处
          }
        }
      }
      index = html.indexOf(escapedMarker, index + escapedMarker.length);
    }
    return null;
  }

  /// JS 字符串字面量的结束引号下标（跳过反斜杠转义）。
  static int _findJsStringEnd(String text, int from) {
    for (var i = from; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x5C) {
        i++;
      } else if (unit == 0x22) {
        return i;
      }
    }
    return -1;
  }

  /// 还原 JS 字符串字面量里的转义。
  static String _unescapeJsString(String text) {
    if (!text.contains(r'\')) return text;
    final buffer = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit != 0x5C || i + 1 >= text.length) {
        buffer.writeCharCode(unit);
        continue;
      }
      final next = text.codeUnitAt(i + 1);
      switch (next) {
        case 0x75: // \uXXXX
          final hex = text.substring(i + 2, math.min(i + 6, text.length));
          final code = int.tryParse(hex, radix: 16);
          if (code != null) {
            buffer.writeCharCode(code);
            i += 5;
          } else {
            buffer.writeCharCode(next);
            i++;
          }
        case 0x6E: // \n
          buffer.write('\n');
          i++;
        case 0x74: // \t
          buffer.write('\t');
          i++;
        case 0x72: // \r
          buffer.write('\r');
          i++;
        default:
          // \" \\ \/ \b \f 等：取反斜杠后的字符本身
          buffer.writeCharCode(next);
          i++;
      }
    }
    return buffer.toString();
  }

  /// 从 [open]（`{`）起做带字符串识别的花括号匹配，返回配对的 `}` 下标。
  static int _matchJsonObjectEnd(String text, int open) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = open; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (unit == 0x5C) {
          escaped = true;
        } else if (unit == 0x22) {
          inString = false;
        }
        continue;
      }
      if (unit == 0x22) {
        inString = true;
      } else if (unit == 0x7B) {
        depth++;
      } else if (unit == 0x7D && --depth == 0) {
        return i;
      }
    }
    return -1;
  }

  /// 网页版取流地址（播放器兜底用）。
  ///
  /// 游客经接口拿到的最高档有时实际只有 720p，而房间页里的取流数据是另一套地址。
  /// 这里解析房间页并返回最高档的全部地址；未开播、轮播或页面拿不到时返回空列表。
  Future<List<String>> getWebPagePlayUrls(String webRid) async {
    final state = await _getRoomDataByHtml(webRid);
    final roomInfo = state["roomStore"]?["roomInfo"]?["room"];
    if (roomInfo is! Map) return const [];
    if ((asT<int?>(roomInfo["status"]) ?? 0) != 2 || roomInfo["videoLoop"] == 1) return const [];

    final qualities = await getPlayQualites(
      detail: LiveRoom(roomId: webRid, data: roomInfo["stream_url"], platform: Sites.douyinSite),
    );
    if (qualities.isEmpty) return const [];
    return List<String>.from(qualities.first.data);
  }

  /// 通过webRid获取直播间Web信息
  /// - [webRid] 直播间RID
  Future<Map> _getRoomDataByApi(String webRid) async {
    String serverUrl = "https://live.douyin.com/webcast/room/web/enter/";
    // 先取 header（初始化 cookie 静态字段），供下面提取真实 msToken
    var requestHeader = await getRequestHeaders();
    var uri = Uri.parse(serverUrl).replace(
      scheme: "https",
      port: 443,
      queryParameters: {
        "aid": '6383',
        "app_name": "douyin_web",
        "live_id": '1',
        "device_platform": "web",
        "enter_from": "web_live",
        "web_rid": webRid,
        "room_id_str": "",
        "enter_source": "",
        "Room-Enter-User-Login-Ab": '0',
        "is_need_double_stream": 'false',
        "cookie_enabled": 'true',
        "screen_width": '1980',
        "screen_height": '1080',
        "browser_language": "zh-CN",
        "browser_platform": "Win32",
        "browser_name": "Edge",
        "browser_version": "125.0.0.0",
        // 官方网页 enter 请求带 msToken；匿名无真实值时给空串占位（上游同款）
        "msToken": _msTokenFromCookie(cookie),
      },
    );
    var requestUrl = DouyinUtils.signFullUrl(uri.toString());
    var result = await HttpClient.instance.getJson(requestUrl, header: requestHeader);

    return result["data"];
  }

  /// 从 cookie 串提取 msToken（用户配置/匿名 set-cookie 里可能有）
  static String _msTokenFromCookie(String cookie) {
    const key = 'msToken=';
    final idx = cookie.indexOf(key);
    if (idx < 0) return '';
    final end = cookie.indexOf(';', idx);
    return end < 0 ? cookie.substring(idx + key.length) : cookie.substring(idx + key.length, end);
  }

  /// 通过roomId获取直播间信息
  /// - [roomId] 直播间ID
  Future<Map> _getRoomDataByRoomId(String roomId) async {
    var result = await HttpClient.instance.getJson(
      'https://webcast.amemv.com/webcast/room/reflow/info/',
      queryParameters: {
        "type_id": 0,
        "live_id": 1,
        "room_id": roomId,
        "sec_user_id": "",
        "version_code": "99.99.99",
        "app_id": 6383,
      },
      header: await getRequestHeaders(),
    );
    return result;
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({required LiveRoom detail}) async {
    List<LivePlayQuality> qualities = [];

    var qulityList = detail.data["live_core_sdk_data"]["pull_data"]["options"]["qualities"];
    var streamData = detail.data["live_core_sdk_data"]["pull_data"]["stream_data"].toString();

    if (!streamData.startsWith('{')) {
      var flvList = (detail.data["flv_pull_url"] as Map).values.cast<String>().toList();
      var hlsList = (detail.data["hls_pull_url_map"] as Map).values.cast<String>().toList();
      for (var quality in qulityList) {
        int level = quality["level"];
        List<String> urls = [];
        var flvIndex = flvList.length - level;
        if (flvIndex >= 0 && flvIndex < flvList.length) {
          urls.add(flvList[flvIndex]);
        }
        var hlsIndex = hlsList.length - level;
        if (hlsIndex >= 0 && hlsIndex < hlsList.length) {
          urls.add(hlsList[hlsIndex]);
        }
        var qualityItem = LivePlayQuality(quality: quality["name"], sort: level, data: urls);
        if (urls.isNotEmpty) {
          qualities.add(qualityItem);
        }
      }
    } else {
      var qualityData = json.decode(streamData)["data"] as Map;
      for (var quality in qulityList) {
        List<String> urls = [];
        var flvUrl = qualityData[quality["sdk_key"]]?["main"]?["flv"]?.toString();

        if (flvUrl != null && flvUrl.isNotEmpty) {
          urls.add(flvUrl);
        }
        var hlsUrl = qualityData[quality["sdk_key"]]?["main"]?["hls"]?.toString();
        if (hlsUrl != null && hlsUrl.isNotEmpty) {
          urls.add(hlsUrl);
        }
        var qualityItem = LivePlayQuality(quality: quality["name"], sort: quality["level"], data: urls);
        if (urls.isNotEmpty) {
          qualities.add(qualityItem);
        }
      }
    }

    qualities.sort((a, b) => b.sort.compareTo(a.sort));
    return qualities;
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async {
    return quality.data;
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) async {
    // 上游方案：匿名 live 搜索 → 通用流式搜索 → 公开分区检索三级回退，
    // 任一级拿到结果即返回；全部失败返回空列表（不再抛"搜索被限制"）。
    return await DouyinSearch.search(keyword, page: page, pageSize: pageSize);
  }

  @override
  Future<List<LiveAnchorItem>> searchAnchors(String keyword, {int page = 1, int pageSize = 30}) async {
    throw Exception("抖音暂不支持搜索主播，请直接搜索直播间");
  }

  @override
  Future<bool> getLiveStatus({required String platform, required String roomId}) async {
    var result = await getRoomDetail(roomId: roomId, platform: platform);
    return result.status!;
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({required String roomId}) {
    return Future.value(<LiveSuperChatMessage>[]);
  }

  @override
  Future<(bool, String)> sendDanmaku({required String roomId, required String message}) async {
    return (false, i18n('send_danmaku_unsupported'));
  }

  //生成指定长度的16进制随机字符串
  String generateRandomString(int length) {
    var random = math.Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(16));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item.toRadixString(16));
    }
    return stringBuffer.toString();
  }

  // 生成随机的数字
  int generateRandomNumber(int length) {
    var random = math.Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(10));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item);
    }
    return int.tryParse(stringBuffer.toString()) ?? math.Random().nextInt(1000000000);
  }
}

String _douyinOnlineViewers(dynamic room) {
  if (room is! Map) return '';
  final stats = room['room_view_stats'];
  final roomStats = room['stats'];
  final candidates = <dynamic>[
    // 匿名首页 Feed 把并发在线人数放在 room 顶层（上游 v2.9.7 优化），
    // 顶层字段须排在嵌套兼容字段之前，避免过期的嵌套占位值掩盖真实在线数。
    room['user_count'],
    room['user_count_str'],
    room['online_user_count'],
    room['online_user_for_anchor'],
    if (stats is Map) stats['user_count'],
    if (stats is Map) stats['online_user_count'],
    if (stats is Map) stats['online_user_for_anchor'],
    if (roomStats is Map) roomStats['user_count'],
    if (roomStats is Map) roomStats['online_user_count'],
    if (roomStats is Map) roomStats['online_user_for_anchor'],
  ];
  for (final value in candidates) {
    final text = value?.toString().trim() ?? '';
    if (LiveRoom.parseAudienceNumber(text) > 0) return text;
  }
  return '';
}
