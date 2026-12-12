import 'dart:developer' as developer;

import 'package:pure_live/common/index.dart';
import 'package:pure_live/tv/core/tv_device_service.dart';
import 'package:pure_live/core/site/huya_site.dart';
import 'package:pure_live/core/site/bilibili_site.dart';
import 'package:pure_live/core/site/douyu/douyu_utils.dart';
import 'package:pure_live/model/live_play_quality.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:pure_live/player/utils/player_consts.dart';
import 'package:pure_live/modules/live_play/states/load_type.dart';
import 'package:pure_live/modules/live_play/states/live_play_state.dart';
import 'package:pure_live/modules/live_play/controllers/player_state.dart';
import 'package:pure_live/modules/live_play/controllers/live_play_controller.dart';
import 'package:pure_live/modules/live_play/widgets/video_player/video_controller.dart';

class PlayerController extends GetxController {
  PlayerController(this._main);

  final LivePlayController _main;
  late Site currentSite;

  LivePlayState get _state => _main.state.value;
  LiveRoom? get currentRoom => _state.room.detail;

  void initSite(Site site) {
    currentSite = site;
  }

  Future<Map<String, String>> getHeaders() async {
    Map<String, String> headers = {};

    if (currentSite.id == Sites.bilibiliSite) {
      final cookie = SettingsService.to.cookieManager.bilibiliCookie.v.trim();
      final roomId = currentRoom?.roomId ?? '';
      headers = {
        'user-agent': BiliBiliSite.kDefaultUserAgent,
        'origin': 'https://live.bilibili.com',
        'referer': 'https://live.bilibili.com/$roomId',
        if (cookie.isNotEmpty) 'cookie': cookie,
      };
    } else if (currentSite.id == Sites.huyaSite) {
      final ua = await HuyaSite().getHuYaUA();
      headers = {"user-agent": ua, "origin": "https://www.huya.com"};
    }

    return headers;
  }

  Future<void> setPlayer({required String roomId}) async {
    final room = currentRoom;
    if (room == null) return;

    final headers = await getHeaders();
    final playerState = _state.player;

    GlobalPlayerState().setCurrentRoom(roomId);

    final videoController = VideoController(
      room: room,
      playUrs: playerState.playUrls,
      datasource: playerState.playUrlSafe,
      allowScreenKeepOn: SettingsService.to.app.enableScreenKeepOn.v,
      headers: headers,
      qualiteName: playerState.qualitySafe.quality,
      currentLineIndex: playerState.currentLineIndex,
      currentQuality: playerState.currentQuality,
      isAudioOnly: playerState.isCurrentRoomAudioOnly,
      onAudioOnlyChanged: _main.setCurrentRoomAudioOnlyFromUser,
    );

    _main.updatePlayer(videoController: videoController);
  }

  /// 斗鱼取流失败时的登录态引导：电视端引导从手机互推登录态；
  /// 手机 / 平板端提示登录态可能过期，去账号页重新登录。
  String _douyuLoginHint(String base) {
    if (currentRoom?.platform?.toLowerCase() != Sites.douyuSite) return base;
    // 本地已经没有可用登录态（账号 cookie 失效/未同步）时，取流走的就是纯游客
    // 链路——此时再提示「去登录」是误导（游客兜底已经跑过了，仍然失败）。
    if (!DouyuUtils.hasUsableAccountSession) return base;
    final hint = TvDeviceService.isTv ? i18n('douyu_login_hint_tv') : i18n('douyu_login_expired_hint');
    return '$base' + '\n' + hint;
  }

  Future<void> getPlayQualites() async {
    try {
      final room = currentRoom;
      if (room == null) return;

      final playQualites = await currentSite.liveSite.getPlayQualites(detail: room);

      if (playQualites.isEmpty) {
        ToastUtil.show(_douyuLoginHint(i18n('cannot_read_video_info')));
        _main.updateRoom(success: false);
        return;
      }

      _main.updatePlayer(qualites: playQualites);

      if (!_state.player.hasUseDefaultResolution) {
        await _setDefaultResolution(playQualites);
      }

      await getPlayUrl();
    } on BiliRoomRestrictedException catch (error) {
      // 平台主动不下发流（付费房 / 封禁 / 需密码 / 未开播）：换参数没用，
      // 直接告诉用户真实原因，别报笼统的「读取视频信息失败」让人以为是 bug。
      developer.log(
        'Play blocked by platform: ${error.restriction.name}',
        name: 'PlayerController',
      );
      ToastUtil.show(_biliRestrictionHint(error.restriction));
      _main.updateRoom(success: false);
    } catch (error, stackTrace) {
      developer.log(
        'Play quality loading failed (${error.runtimeType})',
        name: 'PlayerController',
        stackTrace: stackTrace,
      );
      ToastUtil.show(_douyuLoginHint(i18n('read_video_failed')));
      _main.updateRoom(success: false);
    }
  }

  /// B站平台限制对应的提示文案。
  String _biliRestrictionHint(BiliRoomRestriction restriction) {
    switch (restriction) {
      case BiliRoomRestriction.paid:
        return i18n('bili_room_paid');
      case BiliRoomRestriction.locked:
        return i18n('bili_room_locked');
      case BiliRoomRestriction.needPassword:
        return i18n('bili_room_need_password');
      case BiliRoomRestriction.carousel:
        return i18n('bili_room_carousel');
      case BiliRoomRestriction.offline:
        return i18n('bili_room_offline');
    }
  }

  Future<void> _setDefaultResolution(List<LivePlayQuality> playQualites) async {
    String userPrefer;
    final List<ConnectivityResult> connectivityResult = await (Connectivity().checkConnectivity());

    if (connectivityResult.contains(ConnectivityResult.mobile)) {
      userPrefer = SettingsService.to.player.preferResolutionCellular.v;
    } else {
      userPrefer = SettingsService.to.player.preferResolution.v;
    }

    final availableQualities = playQualites.map((e) => e.quality).toList();
    final matchedIndex = availableQualities.indexOf(userPrefer);

    if (matchedIndex != -1) {
      _main.updatePlayer(currentQuality: matchedIndex, hasUseDefaultResolution: true);
      return;
    }

    final systemResolutions = PlayerConsts.resolutions;
    final preferLevel = systemResolutions.indexOf(userPrefer);
    final preferRatio = preferLevel / (systemResolutions.length - 1);
    final targetIndex = (preferRatio * (availableQualities.length - 1)).round().clamp(0, availableQualities.length - 1);

    _main.updatePlayer(currentQuality: targetIndex, hasUseDefaultResolution: true);
  }

  Future<void> getPlayUrl() async {
    final room = currentRoom;
    if (room == null) return;

    final playerState = _state.player;
    if (playerState.qualites.isEmpty || playerState.currentQuality >= playerState.qualites.length) return;

    final playUrl = await currentSite.liveSite.getPlayUrls(
      detail: room,
      quality: playerState.qualites[playerState.currentQuality],
    );

    if (playUrl.isEmpty) {
      ToastUtil.show(i18n('cannot_read_play_url'));
      _main.updateRoom(success: false);
      return;
    }

    _main.updatePlayer(playUrls: playUrl);
    await setPlayer(roomId: room.roomId!);
    _main.updateRoom(success: true);
  }

  /// 断流/踢线自愈用：只重新调取流接口拿新签名地址（斗鱼地址有时效，
  /// 踢线后旧地址签名失效），不动清晰度选择、不触发播放器重建。
  Future<List<String>> refetchPlayUrls() async {
    final room = currentRoom;
    final playerState = _state.player;
    if (room == null || playerState.qualites.isEmpty || playerState.currentQuality >= playerState.qualites.length) {
      return const [];
    }
    return currentSite.liveSite.getPlayUrls(
      detail: room,
      quality: playerState.qualites[playerState.currentQuality],
    );
  }

  Future<void> changeCurrentRoomAudioOnly(bool value) async {
    if (_state.player.isCurrentRoomAudioOnly == value) return;
    await GlobalPlayerService.instance.playerManager.hardDispose();
    await destroyPlayer();
    _main.updatePlayer(isCurrentRoomAudioOnly: value);
    // 参照 1.1.1：切换时重新拉取房间与播放地址。斗鱼等平台直播地址有时效，
    // 直接用缓存的旧地址重建播放器会因地址过期而报"播放源异常"。
    await _main.onInitPlayerState(reloadDataType: ReloadDataType.refreash);
  }

  Future<void> destroyPlayer() async {
    await _state.player.videoController?.destory();
    _main.updatePlayer(videoController: null);
  }
}
