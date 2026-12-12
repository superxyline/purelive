import 'dart:math';
import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:pure_live/common/index.dart';
import 'package:timezone/timezone.dart' as tz;
import 'package:pure_live/core/common/log.dart';
import 'package:timezone/data/latest.dart' as tz;
import 'package:pure_live/plugins/race_http.dart';
import 'package:pure_live/model/live_category.dart';
import 'package:pure_live/core/common/core_log.dart';
import 'package:pure_live/core/tars/huya_user_id.dart';
import 'package:pure_live/model/live_anchor_item.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/model/live_play_quality.dart';
import 'package:pure_live/core/interface/live_site.dart';
import 'package:easy_localization/easy_localization.dart';
import 'package:pure_live/core/danmaku/huya_danmaku.dart';
import 'package:pure_live/core/site/huya_room_fallback.dart';
import 'package:pure_live/common/utils/githup_mirror.dart';
import 'package:pure_live/pkg/tars/net/base_tars_http.dart';
import 'package:pure_live/core/interface/live_danmaku.dart';
import 'package:pure_live/core/tars/get_cdn_token_ex_req.dart';
import 'package:pure_live/core/tars/get_cdn_token_ex_resp.dart';
import 'package:pure_live/core/tars/get_game_event_message_board_req.dart';
import 'package:pure_live/core/tars/get_game_event_message_board_rsp.dart';
import 'package:pure_live/core/tars/game_event_message_board_panel.dart';
import 'package:pure_live/modules/live_play/controllers/player_controller.dart';

class HuyaSite implements LiveSite {
  @override
  String id = Sites.huyaSite;
  static const baseUrl = "https://m.huya.com/";
  @override
  String name = "虎牙直播";
  @override
  LiveDanmaku getDanmaku() => HuyaDanmaku();
  final Map<String, Future<String>> _tokenCache = {};
  static String? playUserAgent;

  // ignore: constant_identifier_names
  static const String HYSDK_UA = "HYSDK(Windows,30000002)_APP(pc_exe&7100004&official)_SDK(trans&2.40.0.6448)";
  static Map<String, String> requestHeaders = {'Origin': baseUrl, 'Referer': baseUrl, 'User-Agent': HYSDK_UA};
  final BaseTarsHttp tupClient = BaseTarsHttp("http://wup.huya.com", "liveui", headers: requestHeaders);

  /// Huya's public room detail currently returns `userCount` and
  /// `totalCount` as the same multi-million popularity value. Treating
  /// `userCount` as a concurrent head count relabels heat as people online.
  /// Current website captures show URI 8006 `iAttendeeCount` in the same
  /// multi-million range, so it is also kept as popularity rather than a
  /// concurrent-viewer head count.
  static ({String popularity, String onlineViewers}) parseRoomAudience(Map<String, dynamic>? liveData) {
    final totalCount = liveData?['totalCount']?.toString().trim() ?? '';
    final userCount = liveData?['userCount']?.toString().trim() ?? '';
    return (popularity: totalCount.isNotEmpty ? totalCount : userCount, onlineViewers: '');
  }

  @override
  Future<List<LiveCategory>> getCategores(int page, int pageSize) async {
    List<LiveCategory> categories = [
      LiveCategory(id: "1", name: "网游", children: []),
      LiveCategory(id: "2", name: "单机", children: []),
      LiveCategory(id: "8", name: "娱乐", children: []),
      LiveCategory(id: "3", name: "手游", children: []),
    ];

    for (var item in categories) {
      var items = await getSubCategores(item);
      item.children.addAll(items);
    }
    return categories;
  }

  final String kUserAgent =
      "Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/90.0.4430.91 Mobile Safari/537.36 Edg/117.0.0.0";

  Future<List<LiveArea>> getSubCategores(LiveCategory liveCategory) async {
    var result = await HttpClient.instance.getJson(
      "https://live.cdn.huya.com/liveconfig/game/bussLive",
      queryParameters: {"bussType": liveCategory.id},
    );

    List<LiveArea> subs = [];
    for (var item in result["data"]) {
      var gid = (item["gid"])?.toInt().toString();
      var subCategory = LiveArea(
        areaId: gid!,
        areaName: item["gameFullName"].toString(),
        areaType: liveCategory.id,
        platform: Sites.huyaSite,
        areaPic: "https://huyaimg.msstatic.com/cdnimage/game/$gid-MS.jpg",
        typeName: liveCategory.name,
      );
      subs.add(subCategory);
    }

    return subs;
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://www.huya.com/cache.php",
      queryParameters: {
        "m": "LiveList",
        "do": "getLiveListByPage",
        "tagAll": 0,
        "gameId": category.areaId,
        "page": page,
      },
      header: {"user-agent": kUserAgent, "Cookie": SettingsService.to.cookieManager.huyaCookie.v},
    );
    var result = json.decode(resultText);
    var items = <LiveRoom>[];
    for (var item in result["data"]["datas"]) {
      var cover = item["screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }
      var title = item["introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["roomName"]?.toString() ?? "";
      }
      var roomItem = LiveRoom(
        roomId: item["profileRoom"].toString(),
        title: title,
        cover: cover,
        nick: item["nick"].toString(),
        watching: item["totalCount"].toString(),
        popularity: item["totalCount"].toString(),
        audienceMetricType: AudienceMetricType.popularity,
        avatar: item["avatar180"],
        area: item["gameFullName"].toString(),
        liveStatus: LiveStatus.live,
        status: true,
        platform: Sites.huyaSite,
      );
      items.add(roomItem);
    }
    return items;
  }

  @override
  Future<List<LivePlayQuality>> getPlayQualites({required LiveRoom detail}) {
    final urlData = detail.data as HuyaUrlDataModel;
    final rates = urlData.bitRates.isEmpty
        ? <HuyaBitRateModel>[HuyaBitRateModel(name: "原画", bitRate: 0)]
        : urlData.bitRates;
    // 只暴露平台真实返回的档位：4K 是会员专属，普通账号取流会失败，直接不展示；
    // 同码率重复档只留第一个（上游 parsePlayQualities 同策略）。
    final unique = <int, HuyaBitRateModel>{};
    for (final rate in rates) {
      if (rate.bitRate < 0 || rate.name.trim().isEmpty) continue;
      if (rate.name.trim() == "4K") continue;
      unique.putIfAbsent(rate.bitRate, () => rate);
    }
    if (unique.isEmpty) {
      unique[0] = HuyaBitRateModel(name: "原画", bitRate: 0);
    }
    final qualities = unique.values
        .map(
          (item) => LivePlayQuality(
            data: {"urls": urlData.lines, "bitRate": item.bitRate},
            quality: item.name,
          ),
        )
        .toList();
    return Future.value(qualities);
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async {
    var ls = <String>[];
    for (var element in quality.data["urls"]) {
      var line = element as HuyaLineModel;
      var url = await getPlayUrl(line, quality.data["bitRate"]);
      ls.add(url);
    }
    return ls;
  }

  List<String> uaList = [
    'https://raw.kkgithub.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://wget.la/https://raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://hk.gh-proxy.org/https:/raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://ghfast.top/https://raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://gh.catmak.name/https://raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://ghproxy.net/https://raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://fastly.jsdelivr.net/gh/liuchuancong/pure_live@master/assets/play_config.json',
    'https://g.blfrp.cn/https://raw.githubusercontent.com/liuchuancong/pure_live/master/assets/play_config.json',
    'https://cdn.jsdelivr.net/gh/liuchuancong/pure_live@master/assets/play_config.json',
  ];
  Future<String> getHuYaUA() async {
    if (playUserAgent != null) {
      return playUserAgent!;
    }
    final mirror = GitHubMirror(owner: 'liuchuancong', repo: 'pure_live', branch: 'master');
    final urls = mirror.mirrors('assets/play_config.json');
    final data = await RaceHttp.fetchJson(urls);
    final String? ua = data?['huya']?['user_agent'];
    if (ua != null) {
      playUserAgent = ua;
    }
    Log.d("HuyaSite: getHuYaUA: $ua");
    return playUserAgent!;
  }

  Future<String> getPlayUrl(HuyaLineModel line, int bitRate) async {
    var antiCode = await getCndTokenInfoEx(line.streamName);
    antiCode = buildAntiCode(line.streamName, line.presenterUid, antiCode);
    var url = '${line.line}/${line.streamName}.flv?$antiCode&codec=264';
    if (bitRate > 0) {
      url += "&ratio=$bitRate";
    }
    return url;
  }

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async {
    try {
      var resultText = await HttpClient.instance.getJson(
        "https://www.huya.com/cache.php",
        queryParameters: {"m": "LiveList", "do": "getLiveListByPage", "tagAll": 0, "page": page},
        header: {
          "user-agent": kUserAgent,
          "Cookie": SettingsService.to.cookieManager.huyaCookie.v,
          "Origin": "https://www.huya.com",
          "Referer": "https://www.huya.com/",
        },
      );

      var result = json.decode(resultText);
      var items = <LiveRoom>[];
      for (var item in result["data"]["datas"]) {
        var cover = item["screenshot"].toString();
        if (!cover.contains("?")) {
          cover += "?x-oss-process=style/w338_h190&";
        }
        var title = item["introduction"]?.toString() ?? "";
        if (title.isEmpty) {
          title = item["roomName"]?.toString() ?? "";
        }
        var roomItem = LiveRoom(
          roomId: item["profileRoom"].toString(),
          title: title,
          cover: cover,
          area: item["gameFullName"].toString(),
          nick: item["nick"].toString(),
          avatar: item["avatar180"],
          watching: item["totalCount"].toString(),
          popularity: item["totalCount"].toString(),
          audienceMetricType: AudienceMetricType.popularity,
          platform: Sites.huyaSite,
          liveStatus: LiveStatus.live,
          status: true,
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
    // 粉丝数在房间页 TT_PROFILE_INFO.fans，mp 接口不提供，与详情并行拉取；
    // 列表刷新（light）时卡片不展示粉丝数，跳过这次房间页抓取。
    final results = await Future.wait<dynamic>([
      HttpClient.instance.getText(
        'https://mp.huya.com/cache.php?m=Live&do=profileRoom&roomid=$roomId&showSecret=1',
        header: {
          'Accept': '*/*',
          'Origin': 'https://www.huya.com',
          'Referer': 'https://www.huya.com/',
          'Sec-Fetch-Dest': 'empty',
          'Sec-Fetch-Mode': 'cors',
          'Sec-Fetch-Site': 'same-site',
          "user-agent": kUserAgent,
          "Cookie": SettingsService.to.cookieManager.huyaCookie.v,
        },
      ),
      light ? Future.value('') : _fetchFansCount(roomId),
    ]);
    final resultText = results[0] as String;
    final fansCount = results[1] as String;
    var result = json.decode(resultText);
    if (result['status'] == 200 && result['data']['stream'] != null) {
      final room = _buildRoomFromProfileData(result['data'], roomId);
      if (fansCount.isNotEmpty) room.followers = fansCount;
      return room;
    } else {
      return await _buildRoomWithFallback(platform, roomId, fansHint: fansCount, light: light);
    }
  }

  /// 从房间页 HTML 提取 TT_PROFILE_INFO.fans（主播粉丝数）；失败返回空串。
  Future<String> _fetchFansCount(String roomId) async {
    try {
      final pageText = await HttpClient.instance.getText(
        'https://www.huya.com/$roomId',
        queryParameters: const {},
        header: {
          'user-agent': kUserAgent,
          'referer': 'https://www.huya.com/',
        },
      );
      return RegExp(r'"fans"\s*:\s*"?(\d{2,})"?').firstMatch(pageText)?.group(1) ?? '';
    } catch (_) {
      return '';
    }
  }

  /// mp 接口失败时的回退：隐藏 WebView 加载房间页（真实 JS 环境可通过
  /// 虎牙风控），组装成 profileRoom 同构数据后走同一解析；仍失败则按
  /// 错误房间处理（播放中返回当前房间避免打断观看）。
  Future<LiveRoom> _buildRoomWithFallback(
    String platform,
    String roomId, {
    String fansHint = '',
    bool light = false,
  }) async {
    try {
      final pageData = await fetchHuyaRoomInfoViaWebview(roomId);
      if (pageData != null && pageData.streamLines.isNotEmpty) {
        final room = _buildRoomFromProfileData(_assembleProfileDataFromPage(pageData), roomId);
        if (fansHint.isNotEmpty) {
          room.followers = fansHint;
        } else if (pageData.fans > 0) {
          room.followers = pageData.fans.toString();
        }
        return room;
      }
    } catch (e) {
      CoreLog.error(e);
    }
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

  /// 把网页回退数据组装成 profileRoom 的 data 结构；
  /// 开播状态以流列表非空为准（匿名 TT_ROOM_DATA 不可靠）。
  Map<String, dynamic> _assembleProfileDataFromPage(HuyaRoomPageData page) {
    final streams = page.streamLines;
    return <String, dynamic>{
      'liveStatus': streams.isNotEmpty ? 'ON' : 'OFF',
      'welcomeText': '',
      'profileInfo': {'nick': page.nick, 'avatar180': page.avatar, 'uid': page.uid, 'fans': page.fans},
      'liveData': {
        'screenshot': page.screenshot,
        'introduction': page.introduction,
        'gameFullName': page.gameFullName,
        'gid': page.gid,
        'startTime': page.startTimeSec,
        'totalCount': page.totalCount,
      },
      'stream': {
        'baseSteamInfoList': streams,
        'flv': {
          'multiLine': [
            for (final line in streams)
              {'cdnType': line['sCdnType']?.toString() ?? '', 'url': line['sFlvUrl']?.toString() ?? ''},
          ],
        },
        'hls': {
          'multiLine': [
            for (final line in streams)
              {'cdnType': line['sCdnType']?.toString() ?? '', 'url': line['sHlsUrl']?.toString() ?? ''},
          ],
        },
        'rateArray': <dynamic>[],
      },
    };
  }

  /// 解析 mp.huya.com profileRoom 的 data（或网页回退的同构数据）为 LiveRoom。
  LiveRoom _buildRoomFromProfileData(dynamic data, String roomId) {
      var topSid = 0;
      var subSid = 0;
      var huyaLines = <HuyaLineModel>[];
      var huyaBiterates = <HuyaBitRateModel>[];
      //读取可用线路

      var baseSteamInfoList = data['stream']['baseSteamInfoList'] as List<dynamic>;

      var flvLines = data['stream']['flv']['multiLine'];
      var hlsLines = data['stream']['hls']['multiLine'];
      if (flvLines != null) {
        for (var item in flvLines) {
          if ((item["url"]?.toString() ?? "").isNotEmpty) {
            var currentStream = baseSteamInfoList.firstWhere(
              (element) => element["sCdnType"] == item["cdnType"],
              orElse: () => null,
            );
            if (currentStream != null) {
              topSid = currentStream["lChannelId"].runtimeType == String
                  ? int.tryParse(currentStream["lChannelId"].toString()) ?? 0
                  : currentStream["lChannelId"];
              subSid = currentStream["lSubChannelId"].runtimeType == String
                  ? int.tryParse(currentStream["lSubChannelId"].toString()) ?? 0
                  : currentStream["lSubChannelId"];
              huyaLines.add(
                HuyaLineModel(
                  line: currentStream['sFlvUrl'],
                  lineType: HuyaLineType.flv,
                  flvAntiCode: currentStream["sFlvAntiCode"].toString(),
                  hlsAntiCode: currentStream["sHlsAntiCode"].toString(),
                  streamName: currentStream["sStreamName"].toString(),
                  cdnType: item["sCdnType"].toString(),
                  presenterUid: topSid,
                ),
              );
            }
          }
        }
      }

      if (hlsLines != null) {
        for (var item in hlsLines) {
          if ((item["url"]?.toString() ?? "").isNotEmpty) {
            var currentStream = baseSteamInfoList.firstWhere(
              (element) => element["sCdnType"] == item["cdnType"],
              orElse: () => null,
            );
            if (currentStream != null) {
              topSid = currentStream["lChannelId"].runtimeType == String
                  ? int.tryParse(currentStream["lChannelId"].toString()) ?? 0
                  : currentStream["lChannelId"];
              subSid = currentStream["lSubChannelId"].runtimeType == String
                  ? int.tryParse(currentStream["lSubChannelId"].toString()) ?? 0
                  : currentStream["lSubChannelId"];
              huyaLines.add(
                HuyaLineModel(
                  line: currentStream['sHlsUrl'],
                  lineType: HuyaLineType.hls,
                  flvAntiCode: currentStream["sFlvAntiCode"].toString(),
                  hlsAntiCode: currentStream["sHlsAntiCode"].toString(),
                  streamName: currentStream["sStreamName"].toString(),
                  cdnType: item["sCdnType"].toString(),
                  presenterUid: topSid,
                ),
              );
            }
          }
        }
      }
      //清晰度
      var biterates = data['liveData']['bitRateInfo'] != null
          ? jsonDecode(data['liveData']['bitRateInfo'])
          : data['stream']['flv']['rateArray'];
      for (var item in biterates) {
        var name = item["sDisplayName"].toString();
        if (huyaBiterates.map((e) => e.name).toList().every((element) => element != name)) {
          huyaBiterates.add(HuyaBitRateModel(bitRate: item["iBitRate"], name: name));
        }
      }
      bool isXingxiu = data['liveData']['gid'] == 1663;
      final audience = parseRoomAudience(Map<String, dynamic>.from(data['liveData'] as Map));
      // 虎牙开播时间为 liveData.startTime（秒级时间戳）
      final huyaStartRaw = data['liveData']?['startTime'];
      final huyaStartSec = huyaStartRaw is num
          ? huyaStartRaw.toInt()
          : int.tryParse(huyaStartRaw?.toString() ?? '') ?? 0;
      return LiveRoom(
        cover: data['liveData']?['screenshot'] ?? '',
        watching: audience.popularity,
        onlineViewers: audience.onlineViewers,
        popularity: audience.popularity,
        audienceMetricType: AudienceMetricType.popularity,
        roomId: roomId,
        area: data['liveData']?['gameFullName'] ?? '',
        title: data['liveData']?['introduction'] ?? '',
        nick: data['profileInfo']?['nick'] ?? '',
        avatar: data['profileInfo']?['avatar180'] ?? '',
        introduction: data['liveData']?['introduction'] ?? '',
        notice: data['welcomeText'] ?? '',
        // 粉丝数：登录态 mp 接口的 profileInfo 提供；网页回退组装时无此字段则为空
        // 粉丝数：mp 路径由房间页并行请求填入（followers 赋值）；
        // 网页回退路径从 TT_PROFILE_INFO.fans 组装进 profileInfo
        followers: (data['profileInfo']?['fans'] as num?)?.toString() ?? '',
        status: data['liveStatus'] == "ON" || data['liveStatus'] == "REPLAY",
        liveStatus: data['liveStatus'] == "ON" || data['liveStatus'] == "REPLAY" ? LiveStatus.live : LiveStatus.offline,
        liveStartTime: huyaStartSec > 0 ? huyaStartSec * 1000 : null,
        platform: Sites.huyaSite,
        data: HuyaUrlDataModel(url: "", lines: huyaLines, bitRates: huyaBiterates, uid: "", isXingxiu: isXingxiu),
        danmakuData: HuyaDanmakuArgs(
          uid: int.tryParse(data["profileInfo"]?["uid"]?.toString() ?? "") ?? 0,
          topSid: topSid,
          subSid: subSid,
        ),
        link: "https://www.huya.com/$roomId",
      );
  }

  String? findRoomId(List list, int targetUid, int targetYyid) {
    try {
      final matchingObject = list.firstWhere(
        (item) => item['uid'] == targetUid && item['yyid'] == targetYyid,
        orElse: () => throw StateError("No matching object found"), // 当找不到匹配项时抛出错误
      );
      return matchingObject["room_id"].toString();
    } catch (e) {
      return null;
    }
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://search.cdn.huya.com/",
      queryParameters: {
        "m": "Search",
        "do": "getSearchContent",
        "q": keyword,
        "uid": 0,
        "v": 4,
        "typ": -5,
        "livestate": 0,
        "rows": 20,
        "start": (page - 1) * 20,
      },
    );
    var result = json.decode(resultText);
    var items = <LiveRoom>[];
    var queryList = result["response"]["3"]["docs"] ?? [];
    var responseList = result["response"]["1"]["docs"] ?? [];
    for (var item in queryList) {
      var cover = item["game_screenshot"].toString();
      if (!cover.contains("?")) {
        cover += "?x-oss-process=style/w338_h190&";
      }

      var title = item["game_introduction"]?.toString() ?? "";
      if (title.isEmpty) {
        title = item["game_roomName"]?.toString() ?? "";
      }
      var roomId = findRoomId(responseList, item['uid'], item['yyid']);
      var roomItem = LiveRoom(
        roomId: roomId ?? item["room_id"].toString(),
        title: title,
        cover: cover,
        userId: item["yyid"].toString(),
        nick: item["game_nick"].toString(),
        area: item["gameName"].toString(),
        status: true,
        liveStatus: LiveStatus.live,
        avatar: item["game_imgUrl"].toString(),
        watching: item["game_total_count"].toString(),
        popularity: item["game_total_count"].toString(),
        audienceMetricType: AudienceMetricType.popularity,
        platform: Sites.huyaSite,
      );
      items.add(roomItem);
    }
    return items;
  }

  @override
  Future<List<LiveAnchorItem>> searchAnchors(String keyword, {int page = 1, int pageSize = 30}) async {
    var resultText = await HttpClient.instance.getJson(
      "https://search.cdn.huya.com/",
      queryParameters: {
        "m": "Search",
        "do": "getSearchContent",
        "q": keyword,
        "uid": 0,
        "v": 1,
        "typ": -5,
        "livestate": 0,
        "rows": pageSize,
        "start": (page - 1) * pageSize,
      },
    );
    var result = json.decode(resultText);
    var items = <LiveAnchorItem>[];
    for (var item in result["response"]["1"]["docs"]) {
      var anchorItem = LiveAnchorItem(
        roomId: item["room_id"].toString(),
        avatar: item["game_avatarUrl180"].toString(),
        userName: item["game_nick"].toString(),
        liveStatus: item["gameLiveOn"],
      );
      items.add(anchorItem);
    }
    return items;
  }

  @override
  Future<bool> getLiveStatus({required String platform, required String roomId}) async {
    var resultText = await HttpClient.instance.getText(
      "https://m.huya.com/$roomId",
      queryParameters: {},
      header: {
        "user-agent": kUserAgent,
        'Accept': '*/*',
        'Origin': 'https://www.huya.com',
        'Referer': 'https://www.huya.com/',
        'Sec-Fetch-Dest': 'empty',
        'Sec-Fetch-Mode': 'cors',
        'Sec-Fetch-Site': 'same-site',
      },
    );
    var text = RegExp(
      r"window\.HNF_GLOBAL_INIT.=.\{(.*?)\}.</script>",
      multiLine: false,
    ).firstMatch(resultText)?.group(1);
    var jsonObj = json.decode("{$text}");
    return jsonObj["roomInfo"]["eLiveStatus"] == 2;
  }

  /// 匿名登录获取uid
  Future<String> getAnonymousUid() async {
    var result = await HttpClient.instance.postJson(
      "https://udblgn.huya.com/web/anonymousLogin",
      data: {"appId": 5002, "byPass": 3, "context": "", "version": "2.4", "data": {}},
      header: {
        "user-agent": kUserAgent,
        'Accept': '*/*',
        'Origin': 'https://www.huya.com',
        'Referer': 'https://www.huya.com/',
        'Sec-Fetch-Dest': 'empty',
        'Sec-Fetch-Mode': 'cors',
        'Sec-Fetch-Site': 'same-site',
      },
    );
    return result["data"]["uid"].toString();
  }

  String getUUid(String cookie, String streamName) {
    return getUid(cookie, streamName).toString();
  }

  int getUid(String cookie, String streamName) {
    try {
      if (cookie.contains('yyuid=')) {
        final match = RegExp(r'yyuid=(\d+)').firstMatch(cookie);
        if (match != null && match.groupCount >= 1) {
          return int.parse(match.group(1)!);
        }
      }
      final parts = streamName.split('-');
      if (parts.isNotEmpty) {
        final anchorUid = int.tryParse(parts[0]);
        if (anchorUid != null && anchorUid > 0) {
          return anchorUid;
        }
      }
    } catch (e) {
      // 在这里可以选择打印错误信息或采取其他措施
      debugPrint('An error occurred: $e');
    }
    // 如果没有找到有效的UID，则生成一个随机数
    final random = Random();
    return 1400000000000 + random.nextInt(100000000000); // 生成范围内的随机整数
  }

  String processAnticode(String anticode, String streamName) {
    var query = Uri.splitQueryString(anticode);
    final uid = int.parse(getUUid(SettingsService.to.cookieManager.huyaCookie.v, streamName));
    query["ctype"] = "huya_live";
    query["t"] = "100";

    final convertUid = (uid << 8 | uid >> 24) & 0xFFFFFFFF;
    final wsTime = query["wsTime"]!;

    final seqId = (DateTime.now().millisecondsSinceEpoch + uid).toString();
    int ct = ((int.parse(wsTime, radix: 16) + Random().nextDouble()) * 1000).toInt();
    final fm = utf8.decode(base64.decode(Uri.decodeComponent(query['fm']!)));
    final wsSecretPrefix = fm.split('_').first;
    final wsSecretHash = md5.convert(utf8.encode('$seqId|${query["ctype"]}|${query["t"]}')).toString();
    final wsSecret = md5
        .convert(utf8.encode('${wsSecretPrefix}_${convertUid}_${streamName}_${wsSecretHash}_$wsTime'))
        .toString();
    tz.initializeTimeZones();
    final location = tz.getLocation('Asia/Shanghai');
    final now = tz.TZDateTime.now(location);
    final formatter = DateFormat('yyyyMMddHH');
    final formatted = formatter.format(now);
    DateFormat timeStampFormat = DateFormat("yyyy-MM-dd_HH:mm:ss.SSS");

    // 格式化当前时间
    String formattedDate = timeStampFormat.format(now);
    return Uri(
      queryParameters: {
        "wsSecret": wsSecret,
        "wsTime": wsTime,
        "seqid": seqId,
        "ctype": query["ctype"]!,
        "ver": "1",
        "fs": query["fs"]!,
        "t": query["t"]!,
        "u": convertUid.toString(),
        "uuid": (((ct % 1e10 + Random().nextDouble()) * 1e3).toInt() & 0xFFFFFFFF).toString(),
        "sdk_sid": DateTime.now().millisecondsSinceEpoch.toString(),
        "codec": "264",
        "sv": formatted,
        "dMod": "mseh-0",
        "sdkPcdn": "1_1",
        "a_block": "0",
        "timeStamp": formattedDate,
      },
    ).query;
  }

  /// 留言板客户端：与广场服务不同的 servant（wupui），超时压到 2 秒 ——
  /// 它只是播放的附属请求，不能继承 TARS 默认的超长超时。
  BaseTarsHttp createMessageBoardClient() =>
      BaseTarsHttp("https://wup.huya.com", "wupui", timeOut: 2, headers: requestHeaders);

  /// 拉取虎牙醒目留言（SC）快照。
  ///
  /// [first] = true 返回最新 10 条（进房间铺满），否则只回最新一条（增量通知用）。
  /// 虎牙按「金额 → 等级 → 剩余时间」排序，这里统一改成时间序。
  Future<List<LiveSuperChatMessage>> getHuyaSuperChatMessageList({required int lPid, bool first = false}) async {
    final client = createMessageBoardClient();
    final tid = HuyaUserId()..sHuYaUA = HYSDK_UA;
    final req = GetGameEventMessageBoardReq()
      ..lPid = lPid
      ..tId = tid
      ..iMessageBoardScope = 0
      ..iPageSize = 50;
    try {
      final rsp = await client
          .tupRequest("getHeadLineMessageBoard", req, GetGameEventMessageBoardRsp())
          .timeout(const Duration(seconds: 3));
      final messages = huyaSuperChatsFromPanel(rsp.tMessageBoardPanel);
      messages.sort((a, b) => b.startTime.compareTo(a.startTime));
      if (first) return messages.length > 10 ? messages.sublist(0, 10) : messages;
      return messages.isEmpty ? messages : [messages.first];
    } finally {
      // timeout 只是不再等待，这里把传输关掉，避免反复触发时堆积连接
      client.dio.close(force: true);
    }
  }

  /// 留言板快照 → 统一 SC 模型（解析逻辑与弹幕侧共用一份，避免两处漂移）。
  static List<LiveSuperChatMessage> huyaSuperChatsFromPanel(GameEventMessageBoardPanel panel, {DateTime? now}) =>
      HuyaDanmaku.parseSuperChats(panel, now: now);

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({required String roomId}) async {
    try {
      // 留言板要的是主播频道号 lPid（danmakuData.topSid），不是房间号
      final detail = await getRoomDetail(platform: Sites.huyaSite, roomId: roomId);
      final args = detail.danmakuData;
      if (args is! HuyaDanmakuArgs) return const <LiveSuperChatMessage>[];
      return await getHuyaSuperChatMessageList(lPid: args.topSid, first: true);
    } catch (_) {
      // SC 拉取失败不影响播放
      return const <LiveSuperChatMessage>[];
    }
  }

  @override
  Future<(bool, String)> sendDanmaku({required String roomId, required String message}) async {
    return (false, i18n('send_danmaku_unsupported'));
  }

  // 构造 anticode, python转写
  /// [stream] streamname [presenterUid] 用户id [antiCode] 页面anti
  ///
  /// return ture anticode
  String buildAntiCode(String stream, int presenterUid, String antiCode) {
    var mapAnti = Uri(query: antiCode).queryParametersAll;
    if (!mapAnti.containsKey("fm")) {
      return antiCode;
    }

    var ctype = mapAnti["ctype"]?.first ?? "huya_pc_exe";
    var platformId = int.tryParse(mapAnti["t"]?.first ?? "0");

    bool isWap = platformId == 103;
    var clacStartTime = DateTime.now().millisecondsSinceEpoch;

    CoreLog.i("using $presenterUid | ctype-{$ctype} | platformId - {$platformId} | isWap - {$isWap} | $clacStartTime");

    var seqId = presenterUid + clacStartTime;
    final secretHash = md5.convert(utf8.encode('$seqId|$ctype|$platformId')).toString();

    final convertUid = rotl64(presenterUid);
    final calcUid = isWap ? presenterUid : convertUid;
    final fm = Uri.decodeComponent(mapAnti['fm']!.first);
    final secretPrefix = utf8.decode(base64.decode(fm)).split('_').first;
    var wsTime = mapAnti['wsTime']!.first;
    final secretStr = '${secretPrefix}_${calcUid}_${stream}_${secretHash}_$wsTime';

    final wsSecret = md5.convert(utf8.encode(secretStr)).toString();

    final rnd = Random();
    final ct = ((int.parse(wsTime, radix: 16) + rnd.nextDouble()) * 1000).toInt();
    final uuid = (((ct % 1e10) + rnd.nextDouble()) * 1e3 % 0xffffffff).toInt().toString();
    final Map<String, dynamic> antiCodeRes = {
      'wsSecret': wsSecret,
      'wsTime': wsTime,
      'seqid': seqId,
      'ctype': ctype,
      'ver': '1',
      'fs': mapAnti['fs']!.first,
      'fm': Uri.encodeComponent(mapAnti['fm']!.first),
      't': platformId,
    };
    if (isWap) {
      antiCodeRes.addAll({'uid': presenterUid, 'uuid': uuid});
    } else {
      antiCodeRes['u'] = convertUid;
    }

    return antiCodeRes.entries.map((e) => '${e.key}=${e.value}').join('&');
  }

  /// 随机生成虎牙 SDK UA（如 `adr&13.1.0.3456&official&31`）。
  ///
  /// 同步上游 dart_simple_live 的做法：`getCdnTokenInfoEx` 这类 WUP 请求原来固定用
  /// `pc_exe&7060000&official`，固定 UA 更容易被风控识别，随机平台/子版本/API Level
  /// 可以降低签名请求被拒的概率。
  static String randomSdkUa([Random? random]) {
    final rnd = random ?? Random();
    const platforms = <({String name, String version, bool hasApiLevel})>[
      (name: 'adr', version: '13.1.0', hasApiLevel: true),
      (name: 'ios', version: '13.1.0', hasApiLevel: false),
      (name: 'huya_nftv', version: '2.6.10', hasApiLevel: true),
      (name: 'pc_exe', version: '7000000', hasApiLevel: false),
    ];
    final platform = platforms[rnd.nextInt(platforms.length)];
    var version = platform.version;
    if (platform.name == 'adr' || platform.name == 'huya_nftv') {
      version = '$version.${rnd.nextInt(2000) + 3000}';
    }
    var ua = '${platform.name}&$version&official';
    if (platform.hasApiLevel) {
      ua = '$ua&${rnd.nextInt(9) + 28}';
    }
    return ua;
  }

  /// return sFlvToken
  Future<String> getCndTokenInfoEx(String stream) {
    return _tokenCache.putIfAbsent(stream, () async {
      var func = "getCdnTokenInfoEx";
      var tid = HuyaUserId();
      tid.sHuYaUA = randomSdkUa();
      var tReq = GetCdnTokenExReq();
      tReq.tId = tid;
      tReq.sStreamName = stream;
      var resp = await tupClient.tupRequest(func, tReq, GetCdnTokenExResp());
      return resp.sFlvToken;
    });
  }

  int rotl64(int t) {
    final low = t & 0xFFFFFFFF;
    final rotatedLow = ((low << 8) | (low >> 24)) & 0xFFFFFFFF;
    final high = t & ~0xFFFFFFFF;
    return high | rotatedLow;
  }
}

class HuyaUrlDataModel {
  final String url;
  final String uid;
  List<HuyaLineModel> lines;
  List<HuyaBitRateModel> bitRates;
  final bool isXingxiu;
  HuyaUrlDataModel({
    required this.bitRates,
    required this.lines,
    required this.url,
    required this.uid,
    required this.isXingxiu,
  });
}

enum HuyaLineType { flv, hls }

class HuyaLineModel {
  final String line;
  final String cdnType;
  final String flvAntiCode;
  final String hlsAntiCode;
  final String streamName;
  final HuyaLineType lineType;
  final int presenterUid;
  int bitRate;
  HuyaLineModel({
    required this.line,
    required this.lineType,
    required this.flvAntiCode,
    required this.hlsAntiCode,
    required this.streamName,
    required this.cdnType,
    required this.presenterUid,
    this.bitRate = 0,
  });
  @override
  String toString() {
    return 'HuyaLineModel{line: $line, flvAntiCode: $flvAntiCode, hlsAntiCode: $hlsAntiCode, streamName: $streamName, lineType: $lineType, presenterUid: $presenterUid}';
  }
}

class HuyaBitRateModel {
  final String name;
  final int bitRate;
  HuyaBitRateModel({required this.bitRate, required this.name});
}
