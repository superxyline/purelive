import 'dart:math';
import 'dart:convert';

import 'package:pure_live/common/index.dart';
import 'package:html_unescape/html_unescape.dart';
import 'package:pure_live/model/live_category.dart';
import 'package:pure_live/model/live_anchor_item.dart';
import 'package:pure_live/core/site/douyu/douyu_utils.dart';
import 'package:pure_live/core/common/http_client.dart';
import 'package:pure_live/model/live_play_quality.dart';
import 'package:pure_live/core/interface/live_site.dart';
import 'package:pure_live/core/danmaku/douyu_danmaku.dart';
import 'package:pure_live/core/interface/live_danmaku.dart';
import 'package:pure_live/modules/live_play/controllers/player_controller.dart';

class DouyuSite implements LiveSite {
  @override
  String id = Sites.douyuSite;

  @override
  String name = "斗鱼直播";

  @override
  LiveDanmaku getDanmaku() => DouyuDanmaku();

  @override
  Future<List<LiveCategory>> getCategores(int page, int pageSize) async {
    List<LiveCategory> categories = [];
    var result = await HttpClient.instance.getJson("https://m.douyu.com/api/cate/list");
    var subCateList = result["data"]["cate2Info"] as List;
    for (var item in result["data"]["cate1Info"]) {
      var cate1Id = item["cate1Id"];
      var cate1Name = item["cate1Name"];
      List<LiveArea> subCategories = [];
      subCateList.where((x) => x["cate1Id"] == cate1Id).forEach((element) {
        subCategories.add(
          LiveArea(
            areaPic: element["icon"].toString(),
            areaId: element["cate2Id"].toString(),
            typeName: cate1Name.toString(),
            areaType: cate1Id.toString(),
            platform: Sites.douyuSite,
            areaName: element["cate2Name"].toString(),
          ),
        );
      });
      categories.add(LiveCategory(id: cate1Id.toString(), name: cate1Name.toString(), children: subCategories));
    }
    // 根据ID排序
    categories.sort((a, b) => int.parse(a.id).compareTo(int.parse(b.id)));

    return categories;
  }

  Future<List<LiveArea>> getSubCategories(LiveCategory liveCategory) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/weblist/apinc/getC2List",
      queryParameters: {"shortName": liveCategory.name, "customClassId": liveCategory.id, "offset": 0, "limit": 200},
    );

    List<LiveArea> subs = [];
    for (var item in result["data"]["list"]) {
      subs.add(
        LiveArea(
          areaPic: item["squareIconUrlW"].toString(),
          areaId: item["cid2"].toString(),
          typeName: liveCategory.name,
          areaType: liveCategory.id,
          platform: Sites.douyuSite,
          areaName: item["cname2"].toString(),
        ),
      );
    }

    return subs;
  }

  @override
  Future<List<LiveRoom>> getCategoryRooms(LiveArea category, {int page = 1, int pageSize = 30}) async {
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/gapi/rkc/directory/mixList/2_${category.areaId}/$page",
      queryParameters: {},
    );

    var items = <LiveRoom>[];
    for (var item in result['data']['rl']) {
      if (item["type"] != 1) {
        continue;
      }
      var roomItem = LiveRoom(
        cover: item['rs16'].toString(),
        watching: item['ol'].toString(),
        popularity: item['ol'].toString(),
        audienceMetricType: AudienceMetricType.popularity,
        roomId: item['rid'].toString(),
        title: item['rn'].toString(),
        nick: item['nn'].toString(),
        area: item['c2name'].toString(),
        liveStatus: LiveStatus.live,
        avatar: item['av'].toString().isNotEmpty ? 'https://apic.douyucdn.cn/upload/${item['av']}_middle.jpg' : '',
        status: true,
        platform: Sites.douyuSite,
        // rst=3 即轮播/回放（与 betard 的 videoLoop=1 对应，实测一致）
        isRecord: _isReplayItem(item),
      );
      items.add(roomItem);
    }
    return items;
  }

  /// 列表项是否为轮播/回放：接口字段 rst=3（实测与详情接口 videoLoop=1 一一对应）。
  static bool _isReplayItem(dynamic item) => item is Map && item['rst']?.toString() == '3';

  @override
  Future<List<LivePlayQuality>> getPlayQualites({required LiveRoom detail}) async {
    final roomId = detail.roomId!;
    // 登录快到期就先静默续期：否则过期后只表现为「原画被降成4M」，
    // 用户完全看不出是登录态的问题（见 DouyuUtils.sessionState）。
    await DouyuUtils.ensureFreshSession();
    try {
      return await _fetchPlayQualites(roomId);
    } catch (error) {
      // 兜底：账号 cookie 失效（令牌被吊销）时，斗鱼会把带旧令牌的请求当
      // 「无效登录」，整个取流接口直接报错——比纯游客还惨。这里丢掉所有账号
      // 字段、换一个全新游客设备号再试一次：最高档会被服务端降档（匿名看不了
      // 原画），但至少能播。
      //
      // 注意必须 catch 全部异常而不是只 catch DouyuPlayApiException：签名阶段
      // 取加密描述符失败（边车 403）抛的是 FormatException / DioException，
      // 只按类型捕获会让整轮游客重试根本跑不到——电视端的表现就是
      // 「读取视频信息失败 · 请先登录斗鱼」。
      debugPrint('[douyu] qualities failed with account cookie ($error); retry as guest');
      final guestDid = DouyuUtils.newGuestDeviceId();
      final qualities = await _fetchPlayQualites(roomId, guestDid: guestDid);
      _notifyGuestFallback();
      return qualities;
    }
  }

  /// 取全部档位。[guestDid] 非空时走游客链路（不带任何账号会话字段）。
  Future<List<LivePlayQuality>> _fetchPlayQualites(String roomId, {String? guestDid}) async {
    // 与取流同链路：DouyuUtils 纯 Dart 签名 + getH5PlayV1（rate=-1 拿全档清晰度）。
    // 旧实现走老接口 getH5Play 且依赖从未赋值的 detail.data（表单里是字面量 "null"），
    // 接口报错后又无错误码校验，直接空指针 → 「读取视频信息失败」。
    final args = await DouyuUtils.sign(roomId, rate: -1, cdn: '', guestDid: guestDid);
    final result = await HttpClient.instance.postJson(
      "https://www.douyu.com/lapi/live/getH5PlayV1/$roomId",
      data: args,
      formUrlEncoded: true,
      header: DouyuUtils.requestHeaders(roomId, guestDid),
    );
    if (result is! Map) throw const DouyuPlayApiException('H5 play response is not an object');
    final errorCode = result['error'] ?? result['code'] ?? -1;
    final code = errorCode is num ? errorCode.toInt() : int.tryParse(errorCode.toString()) ?? -1;
    if (code != 0) {
      throw DouyuPlayApiException('H5 play API error $code ${result['msg'] ?? ''}');
    }
    final payload = result['data'];
    if (payload is! Map) throw const DouyuPlayApiException('H5 play response missing data');
    final data = Map<String, dynamic>.from(payload);

    final cdnList = (data['cdnsWithName'] as List?) ?? const [];
    final rates = (data['multirates'] as List?) ?? const [];
    if (rates.isEmpty) {
      throw const DouyuPlayApiException('H5 play response has no qualities');
    }
    var cdns = <String>[];
    for (var item in cdnList) {
      if (item is Map) cdns.add(item['cdn'].toString());
    }
    // 匿名响应偶尔不给 cdnsWithName：空列表会让上层一条线路都试不到，
    // 直接退化成「取不到播放地址」→ 这里补一条空 cdn（= 服务端默认线路）。
    if (cdns.isEmpty) cdns = [''];
    // 如果cdn以scdn开头，将其放到最后
    cdns.sort((a, b) {
      if (a.startsWith("scdn") && !b.startsWith("scdn")) {
        return 1;
      } else if (!a.startsWith("scdn") && b.startsWith("scdn")) {
        return -1;
      }
      return 0;
    });
    final qualities = <LivePlayQuality>[];
    for (var item in rates) {
      if (item is Map) {
        qualities.add(LivePlayQuality(quality: item['name'].toString(), data: DouyuPlayData(item['rate'], cdns)));
      }
    }
    return qualities;
  }

  /// 游客兜底已启用：提示一次（5 分钟内不重复，避免换房/换线连着弹）。
  static DateTime? _guestFallbackNotifiedAt;
  void _notifyGuestFallback() {
    final now = DateTime.now();
    final last = _guestFallbackNotifiedAt;
    if (last != null && now.difference(last) < const Duration(minutes: 5)) return;
    _guestFallbackNotifiedAt = now;
    ToastUtil.show(i18n('douyu_guest_fallback'));
  }

  @override
  Future<List<String>> getPlayUrls({required LiveRoom detail, required LivePlayQuality quality}) async {
    final data = quality.data as DouyuPlayData;
    try {
      final urls = await _collectPlayUrls(detail.roomId!, data);
      if (urls.isNotEmpty) return urls;
    } catch (error) {
      debugPrint('[douyu] collect urls threw with account cookie ($error); retry as guest');
    }

    // 一条线路都没取到（或整轮直接抛异常）：多半是账号 cookie 已不被服务端接受。
    // 换全新游客身份整轮重试一次——登录时能看原画，未登录至少能看（服务端会降档）。
    debugPrint('[douyu] no playable url with account cookie (rate=${data.rate}); retry as guest');
    final guestDid = DouyuUtils.newGuestDeviceId();
    try {
      final guestUrls = await _collectPlayUrls(detail.roomId!, data, guestDid: guestDid);
      if (guestUrls.isNotEmpty) _notifyGuestFallback();
      return guestUrls;
    } catch (error) {
      debugPrint('[douyu] guest url collection failed: $error');
      return const <String>[];
    }
  }

  Future<List<String>> _collectPlayUrls(String roomId, DouyuPlayData data, {String? guestDid}) async {
    // H5 响应带服务端实际确认的 rate（与请求可能不同，匿名时会被降档；
    // 且 rate 代码不是数值可排序的码率：0=原画1080P30、3=超清、2=高清）。
    // 按「实际档==请求档」分组前置，避免把降档转码流当原画播（上游 #853 审计同思路）。
    final matched = <String>[];
    final other = <String>[];
    var alerted = false;
    for (var item in data.cdns) {
      try {
        final r = await getPlayUrlDetail(roomId, data.rate, item, guestDid: guestDid);
        if (r.url.isEmpty) continue;
        if (r.actualRate != null && r.actualRate == data.rate) {
          matched.add(r.url);
        } else {
          if (r.actualRate != null) {
            debugPrint('[douyu-playurl] server clamped rate: requested=${data.rate} actual=${r.actualRate} cdn=$item');
            // 已登录却被降档：多半是 cookie 过期被当成匿名会话，提醒一次
            if (!alerted) {
              alerted = true;
              _alertIfLoginClamped(data.rate, r.actualRate!);
            }
          }
          other.add(r.url);
        }
      } catch (_) {
        // 单条 CDN 失败继续试下一条（上游语义：只淘汰失败候选）。
        // 必须捕获全部异常：签名/加密描述符阶段的异常类型与取流接口不同，
        // 只 catch DouyuPlayApiException 会让整轮直接中断。
      }
    }
    return [...matched, ...other];
  }

  /// 已登录（本地有斗鱼 cookie）却被服务端降档时，提示登录态可能已失效。
  /// 只在请求的是最高档（rate=0 原画）时提醒，避免用户主动选低清晰度时误报。
  void _alertIfLoginClamped(int requestedRate, int actualRate) {
    if (requestedRate != 0) return;
    // 已经没有可用登录态时本来就是游客链路，被降档是预期行为，不提醒。
    if (!DouyuUtils.hasUsableAccountSession) return;
    QualityAlertService.to.reportClamped(
      platform: Sites.douyuSite,
      platformName: '斗鱼',
      requested: '原画',
      actual: douyuRateLabel(actualRate),
    );
  }

  /// 斗鱼档位码 → 展示名。rate 不是可排序码率：0=原画、8/4=蓝光、3=超清、2=高清。
  static String douyuRateLabel(int rate) {
    switch (rate) {
      case 0:
        return '原画';
      case 8:
        return '蓝光8M';
      case 4:
        return '蓝光4M';
      case 3:
        return '超清';
      case 2:
        return '高清';
      default:
        return '低清晰度(rate=$rate)';
    }
  }

  /// 上游 H5 取流：DouyuUtils 纯 Dart 签名 + getH5PlayV1，描述符过期自动强刷重试一次。
  /// 返回 URL；服务端确认档位在 [getPlayUrlDetail] 中一并给出。
  Future<String> getPlayUrl(String roomId, int rate, String cdn) async =>
      (await getPlayUrlDetail(roomId, rate, cdn)).url;

  /// 带服务端实际确认档位的取流（actualRate 为 null 表示响应未给/非法，视为未知档）。
  Future<({String url, int? actualRate})> getPlayUrlDetail(
    String roomId,
    int rate,
    String cdn, {
    String? guestDid,
  }) async {
    Object? lastError;
    // 游客链路没有会话可续期，失败就是失败，交给上层换身份重试。
    final maxAttempts = guestDid == null ? 2 : 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        final args = await DouyuUtils.sign(
          roomId,
          rate: rate,
          cdn: cdn,
          forceRefresh: attempt > 0,
          guestDid: guestDid,
        );
        final result = await HttpClient.instance.postJson(
          "https://www.douyu.com/lapi/live/getH5PlayV1/$roomId",
          data: args,
          formUrlEncoded: true,
          header: DouyuUtils.requestHeaders(roomId, guestDid),
        );
        if (result is! Map) throw const DouyuPlayApiException('H5 play response is not an object');
        final errorCode = result['error'] ?? result['code'] ?? -1;
        final code = errorCode is num ? errorCode.toInt() : int.tryParse(errorCode.toString()) ?? -1;
        if (code != 0) {
          throw DouyuPlayApiException('H5 play API error $code ${result['msg'] ?? ''}');
        }
        final data = result['data'];
        if (data is! Map) throw const DouyuPlayApiException('H5 play response missing data');
        final dataMap = Map<String, dynamic>.from(data);
        // 服务端确认档位：空/非法/负值视为未知（上游审计：不截断小数伪造原画）
        final rawRate = dataMap['rate'];
        final actualRate = rawRate is num ? rawRate.toInt() : int.tryParse(rawRate?.toString() ?? '');
        return (url: parsePlayUrl(dataMap), actualRate: actualRate != null && actualRate >= 0 ? actualRate : null);
      } catch (e) {
        lastError = e;
        if (attempt == 0 && guestDid == null) {
          // 首次失败：可能只是登录态刚过期，强制续期一次再重试
          await DouyuUtils.ensureFreshSession(force: true);
          continue;
        }
        if (e is DouyuPlayApiException) rethrow;
        throw DouyuPlayApiException('H5 play request failed after retry', cause: e);
      }
    }
    throw DouyuPlayApiException('H5 play request failed after retry', cause: lastError);
  }

  /// 上游 parsePlayUrl：rtmp_live 已是完整地址时优先，防止 `base/https://...` 双重拼接。
  static String parsePlayUrl(Map<String, dynamic> data) {
    final unescape = HtmlUnescape();
    final live = unescape.convert(data['rtmp_live']?.toString().trim() ?? '');
    if (_isPlayableUrl(live)) return live;
    for (final baseKey in const <String>['rtmp_url', 'flv_url']) {
      final base = unescape.convert(data[baseKey]?.toString().trim() ?? '');
      if (base.isEmpty || live.isEmpty) continue;
      final combined = '${base.replaceFirst(RegExp(r'/+$'), '')}/${live.replaceFirst(RegExp(r'^/+'), '')}';
      if (_isPlayableUrl(combined)) return combined;
    }
    for (final key in const <String>['player_1', 'stream_url', 'url']) {
      final value = unescape.convert(data[key]?.toString().trim() ?? '');
      if (_isPlayableUrl(value)) return value;
    }
    final flvUrl = unescape.convert(data['flv_url']?.toString().trim() ?? '');
    if (_isDirectMediaUrl(flvUrl)) return flvUrl;
    throw const DouyuPlayApiException('H5 play response has no playable URL');
  }

  static bool _isPlayableUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null && uri.host.isNotEmpty && const {'http', 'https', 'rtmp'}.contains(uri.scheme);
  }

  static bool _isDirectMediaUrl(String value) {
    if (!_isPlayableUrl(value)) return false;
    final path = Uri.parse(value).path.toLowerCase();
    return path.endsWith('.flv') || path.endsWith('.m3u8') || path.endsWith('.mp4');
  }

  @override
  Future<List<LiveRoom>> getRecommendRooms({int page = 1, int pageSize = 30}) async {
    try {
      var result = await HttpClient.instance.getJson(
        "https://www.douyu.com/japi/weblist/apinc/allpage/6/$page",
        queryParameters: {},
      );

      var items = <LiveRoom>[];
      for (var item in result['data']['rl']) {
        if (item["type"] != 1) {
          continue;
        }

        var roomItem = LiveRoom(
          cover: item['rs16'].toString(),
          watching: item['ol'].toString(),
          popularity: item['ol'].toString(),
          audienceMetricType: AudienceMetricType.popularity,
          roomId: item['rid'].toString(),
          title: item['rn'].toString(),
          nick: item['nn'].toString(),
          area: item['c2name'].toString(),
          avatar: item['av'] ?? '',
          platform: Sites.douyuSite,
          status: true,
          liveStatus: LiveStatus.live,
          isRecord: _isReplayItem(item),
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
    try {
      var result = await HttpClient.instance.getJson(
        "https://www.douyu.com/betard/$roomId",
        queryParameters: {},
        header: {
          'referer': 'https://www.douyu.com/$roomId',
          'user-agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43',
        },
      );
      Map roomInfo;
      if (result is String) {
        roomInfo = json.decode(result)["room"];
      } else {
        roomInfo = result["room"];
      }

      // 列表刷新（light）：主播粉丝数不参与卡片渲染，跳过该请求，每房间只发一次
      // betard。取流签名已改为上游 DouyuUtils（纯 Dart，getEncryption 描述符 +
      // getH5PlayV1），不再需要 homeH5Enc 的 crptext。
      var fans = '';
      if (light) {
        fans = '';
      } else {
        fans = await _fetchAnchorFans(roomId);
      }

      // 斗鱼开播时间为 show_time（秒级时间戳）
      final douyuLiveTime = roomInfo["show_time"] is num
          ? (roomInfo["show_time"] as num).toInt()
          : int.tryParse(roomInfo["show_time"]?.toString() ?? '') ?? 0;

      return LiveRoom(
        cover: roomInfo["room_pic"].toString(),
        watching: roomInfo["room_biz_all"]["hot"].toString(),
        popularity: roomInfo["room_biz_all"]["hot"].toString(),
        audienceMetricType: AudienceMetricType.popularity,
        roomId: roomId,
        title: roomInfo["room_name"].toString(),
        nick: roomInfo["owner_name"].toString(),
        avatar: roomInfo["owner_avatar"].toString(),
        introduction: roomInfo["show_details"].toString(),
        area: roomInfo["second_lvl_name"]?.toString() ?? '',
        // 粉丝数：主播卡片接口的 data.roomInfo.fansNum
        followers: fans,
        notice: "",
        liveStatus: roomInfo["show_status"] == 1 ? LiveStatus.live : LiveStatus.offline,
        status: roomInfo["show_status"] == 1,
        liveStartTime: douyuLiveTime > 0 ? douyuLiveTime * 1000 : null,
        danmakuData: roomInfo["room_id"].toString(),
        platform: Sites.douyuSite,
        link: "https://www.douyu.com/$roomId",
        isRecord: roomInfo["videoLoop"] == 1,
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

  /// 斗鱼主播卡片接口里的粉丝数。
  /// betard 接口不含粉丝数（只有 fans_bn 粉丝牌名），open.douyucdn.cn 的
  /// fans_num 已失效恒为 0；该接口免签名免登录，字段在 data.roomInfo.fansNum。
  Future<String> _fetchAnchorFans(String roomId) async {
    try {
      final result = await HttpClient.instance.getJson(
        "https://www.douyu.com/wgapi/livenc/liveweb/getAnchorNewCard",
        queryParameters: {"rid": roomId, "client_sys": "web"},
        header: {
          'referer': 'https://www.douyu.com/$roomId',
          'user-agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.43',
        },
      );
      final decoded = result is String ? json.decode(result) : result;
      final fans = decoded?["data"]?["roomInfo"]?["fansNum"];
      return fans?.toString() ?? '';
    } catch (_) {
      return '';
    }
  }

  @override
  Future<List<LiveRoom>> searchRooms(String keyword, {int page = 1, int pageSize = 30}) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchShow",
      queryParameters: {"kw": keyword, "page": page, "pageSize": 20},
      header: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.51',
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );
    if (result['error'] != 0) {
      throw Exception(result['msg']);
    }
    var items = <LiveRoom>[];

    var queryList = result["data"]["relateShow"] ?? [];
    for (var item in queryList) {
      var liveStatus = (int.tryParse(item["isLive"].toString()) ?? 0) == 1;
      var roomType = (int.tryParse(item["roomType"].toString()) ?? 0);
      var roomItem = LiveRoom(
        roomId: item["rid"].toString(),
        title: item["roomName"].toString(),
        cover: item["roomSrc"].toString(),
        area: item["cateName"].toString(),
        avatar: item["avatar"].toString(),
        liveStatus: liveStatus && roomType == 0 ? LiveStatus.live : LiveStatus.offline,
        status: liveStatus && roomType == 0,
        nick: item["nickName"].toString(),
        platform: Sites.douyuSite,
        watching: item["hot"].toString(),
        popularity: item["hot"].toString(),
        audienceMetricType: AudienceMetricType.popularity,
      );
      items.add(roomItem);
    }
    return items;
  }

  //生成指定长度的16进制随机字符串
  String generateRandomString(int length) {
    var random = Random.secure();
    var values = List<int>.generate(length, (i) => random.nextInt(16));
    StringBuffer stringBuffer = StringBuffer();
    for (var item in values) {
      stringBuffer.write(item.toRadixString(16));
    }
    return stringBuffer.toString();
  }

  @override
  Future<List<LiveAnchorItem>> searchAnchors(String keyword, {int page = 1, int pageSize = 30}) async {
    var did = generateRandomString(32);
    var result = await HttpClient.instance.getJson(
      "https://www.douyu.com/japi/search/api/searchUser",
      queryParameters: {"kw": keyword, "page": page, "pageSize": 20, "filterType": 1},
      header: {
        'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/114.0.0.0 Safari/537.36 Edg/114.0.1823.51',
        'referer': 'https://www.douyu.com/search/',
        'Cookie': 'dy_did=$did;acf_did=$did',
      },
    );

    var items = <LiveAnchorItem>[];
    for (var item in result["data"]["relateUser"]) {
      var liveStatus = (int.tryParse(item["anchorInfo"]["isLive"].toString()) ?? 0) == 1;
      var roomType = (int.tryParse(item["anchorInfo"]["roomType"].toString()) ?? 0);
      var roomItem = LiveAnchorItem(
        roomId: item["anchorInfo"]["rid"].toString(),
        avatar: item["anchorInfo"]["avatar"].toString(),
        userName: item["anchorInfo"]["nickName"].toString(),
        liveStatus: liveStatus && roomType == 0,
      );
      items.add(roomItem);
    }
    return items;
  }

  @override
  Future<bool> getLiveStatus({required String platform, required String roomId}) async {
    var detail = await getRoomDetail(roomId: roomId, platform: platform);
    return detail.status!;
  }

  int parseHotNum(String hn) {
    try {
      var num = double.parse(hn.replaceAll("万", ""));
      if (hn.contains("万")) {
        num *= 10000;
      }
      return num.round();
    } catch (_) {
      return -999;
    }
  }

  @override
  Future<List<LiveSuperChatMessage>> getSuperChatMessage({required String roomId}) {
    //尚不支持
    return Future.value([]);
  }

  @override
  Future<(bool, String)> sendDanmaku({required String roomId, required String message}) async {
    return (false, i18n('send_danmaku_unsupported'));
  }
}

class DouyuPlayData {
  final int rate;
  final List<String> cdns;
  DouyuPlayData(this.rate, this.cdns);
}

class DouyuPlayApiException implements Exception {
  const DouyuPlayApiException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => cause == null ? 'DouyuPlayApiException: $message' : 'DouyuPlayApiException: $message ($cause)';
}
