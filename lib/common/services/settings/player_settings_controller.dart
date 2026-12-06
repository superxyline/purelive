import 'package:pure_live/common/index.dart';
import 'package:pure_live/common/consts/app_consts.dart';
import 'package:pure_live/player/utils/player_consts.dart';

class PlayerSettingsController extends GetxController {
  final RxInt videoFitIndex = hiveInt('videoFitIndex', 0);
  final RxString videoPlayerKey = hiveString('videoPlayerKey', 'mpv');

  final RxString preferResolution = hiveString('preferResolution', PlayerConsts.resolutions.first);
  final RxString preferResolutionCellular = hiveString('preferResolutionCellular', PlayerConsts.resolutions.first);

  final RxBool enableCodec = hiveBool('enableCodec', true);
  final RxBool playerCompatMode = hiveBool('playerCompatMode', false);
  final RxBool customPlayerOutput = hiveBool('customPlayerOutput', false);
  final RxString videoOutputDriver = hiveString('videoOutputDriver', 'gpu');
  final RxString audioOutputDriver = hiveString('audioOutputDriver', 'auto');
  final RxString videoHardwareDecoder = hiveString('videoHardwareDecoder', 'auto');

  final RxBool floatPlay = hiveBool('floatPlay', false);
  final RxBool windowsPipAlwaysOnTop = hiveBool('windowsPipAlwaysOnTop', false);
  // 全局"纯音频模式"开关（参照 1.1.1）：开启后进入直播间即关闭画面仅播放声音；
  // 直播间内的耳机按钮仍可单独切换当前房间，切换结果不覆盖此全局开关。
  final RxBool audioOnly = hiveBool('audioOnly', false);
  final RxBool useHardStopOnExit = hiveBool('useHardStopOnExit', false);

  // ======================
  // 画质增强（仅 media_kit/mpv 内核生效）
  // ======================
  /// Anime4K 超分：off / efficiency（效率优先）/ quality（质量优先）
  final RxString superResolution = hiveString('superResolution', 'off');

  /// 直播缓冲大小（MB）：作用于 mpv demuxer-max-bytes，越大抗抖动越强、延迟越高
  final RxInt liveBufferSizeMB = hiveInt('liveBufferSizeMB', 64);
  static const int maxLiveBufferSizeMB = 512;

  /// 音量均衡（mpv af loudnorm）：解决不同直播间音量忽大忽小
  final RxBool enableVolumeNormalization = hiveBool('enableVolumeNormalization', false);

  /// 音量增强：开启后播放器音量上限从 100% 放宽到 200%。
  /// 超过 100% 的增益由 mpv af 链的 alimiter 实现（level_in 放大 + 0dBFS 限幅防爆）。
  /// mpv 的 volume 属性是三次方曲线（200% = 8 倍增益）直接放大必然硬削波，所以
  /// volume 恒 ≤100%、超出部分挪进 af 滤镜链；Android 版 libmpv 只编译了
  /// alimiter/loudnorm 等少数滤镜，没有 volume 滤镜（用它整条音频链会静音）。
  /// 移动端系统音量无法突破 100%，超出部分以内核增益叠加。
  final RxBool enableVolumeBoost = hiveBool('enableVolumeBoost', false);

  /// 音量滑条/手势的可选上限（随音量增强开关变化）
  double get maxVolume => enableVolumeBoost.v ? maxVolumeBoost : 1.0;
  static const double maxVolumeBoost = 2.0;

  /// B站编码偏好：HEVC(H.265) 优先——同清晰度省约一半带宽，需设备硬解支持；
  /// 线路列表会按偏好把对应编码的流排到前面，可用线路切换手动选择
  final RxBool preferHEVC = hiveBool('preferHEVC', false);

  /// CDN 测速：取流前对各 CDN 主机做 TCP 连接测速，线路按延迟自动排序
  final RxBool enableCdnSpeedTest = hiveBool('enableCdnSpeedTest', false);

  // ======================
  // 竖屏沉浸（上游 3.0.x 移植）
  // ======================
  /// 进入全屏的方向策略：landscape=强制横屏（默认，保持旧行为）/ followSystem / followSource
  final RxString portraitFullscreenPolicy = hiveString('portraitFullscreenPolicy', 'landscape');
  /// 每直播间方向覆盖：JSON `{ "platform:roomId": "portrait"|"landscape" }`（缺省/空=auto 跟随全局）
  final RxString roomOrientationOverridesRaw = hiveString('roomOrientationOverrides', '{}');
  /// 竖屏全屏 + contain 时的沉浸模糊背景（上游 PortraitFullscreenDisplayMode.ambient）
  final RxBool portraitAmbientBackdrop = hiveBool('portraitAmbientBackdrop', true);

  // ======================
  // 重力感应自动全屏
  // ======================
  /// 仅手机 + 横屏源直播间生效：竖持转横持自动进全屏，横持转竖持自动退全屏。
  /// 任何全屏状态变化（手动 / 自动 / 进房间自动全屏）后 10 秒内忽略传感器；
  /// 平放桌面与横竖临界角不触发。默认关闭。
  final RxBool gravityAutoFullscreen = hiveBool('gravityAutoFullscreen', false);

  List<BoxFit> get videoFitArray => AppConsts().videoFitType.map((e) => e['attr'] as BoxFit).toList();

  void changePreferResolution(String resolution) {
    if (PlayerConsts.resolutions.contains(resolution)) {
      preferResolution.v = resolution;
    }
  }

  void changePreferResolutionCellular(String resolution) {
    if (PlayerConsts.resolutions.contains(resolution)) {
      preferResolutionCellular.v = resolution;
    }
  }

  void resetMpvPlayerSettings() {
    enableCodec.v = true;
    playerCompatMode.v = false;
    customPlayerOutput.v = false;
    videoOutputDriver.v = 'gpu';
    audioOutputDriver.v = 'auto';
    videoHardwareDecoder.v = 'auto';
    preferResolution.v = PlayerConsts.resolutions.first;
    preferResolutionCellular.v = PlayerConsts.resolutions.first;
    useHardStopOnExit.v = false;
    superResolution.v = 'off';
    liveBufferSizeMB.v = 64;
    enableVolumeNormalization.v = false;
    preferHEVC.v = false;
    enableCdnSpeedTest.v = false;
  }

  Map<String, dynamic> toJson() {
    return {
      'videoFitIndex': videoFitIndex.v,
      'videoPlayerKey': videoPlayerKey.v,
      'preferResolution': preferResolution.v,
      'preferResolutionCellular': preferResolutionCellular.v,
      'enableCodec': enableCodec.v,
      'playerCompatMode': playerCompatMode.v,
      'customPlayerOutput': customPlayerOutput.v,
      'videoOutputDriver': videoOutputDriver.v,
      'audioOutputDriver': audioOutputDriver.v,
      'videoHardwareDecoder': videoHardwareDecoder.v,
      'floatPlay': floatPlay.v,
      'windowsPipAlwaysOnTop': windowsPipAlwaysOnTop.v,
      'audioOnly': audioOnly.v,
      'useHardStopOnExit': useHardStopOnExit.v,
      'superResolution': superResolution.v,
      'liveBufferSizeMB': liveBufferSizeMB.v,
      'enableVolumeNormalization': enableVolumeNormalization.v,
      'preferHEVC': preferHEVC.v,
      'enableCdnSpeedTest': enableCdnSpeedTest.v,
      'portraitFullscreenPolicy': portraitFullscreenPolicy.v,
      'roomOrientationOverrides': roomOrientationOverridesRaw.v,
      'portraitAmbientBackdrop': portraitAmbientBackdrop.v,
      'gravityAutoFullscreen': gravityAutoFullscreen.v,
    };
  }

  void fromJson(Map<String, dynamic> json) {
    videoFitIndex.v = json['videoFitIndex'] ?? 0;
    videoPlayerKey.v = json['videoPlayerKey'] ?? 'mpv';
    preferResolution.v = json['preferResolution'] ?? PlayerConsts.resolutions.first;
    preferResolutionCellular.v = json['preferResolutionCellular'] ?? PlayerConsts.resolutions.first;
    enableCodec.v = json['enableCodec'] ?? true;
    playerCompatMode.v = json['playerCompatMode'] ?? false;
    customPlayerOutput.v = json['customPlayerOutput'] ?? false;
    videoOutputDriver.v = json['videoOutputDriver'] ?? 'gpu';
    audioOutputDriver.v = json['audioOutputDriver'] ?? 'auto';
    videoHardwareDecoder.v = json['videoHardwareDecoder'] ?? 'auto';
    floatPlay.v = json['floatPlay'] ?? false;
    windowsPipAlwaysOnTop.v = json['windowsPipAlwaysOnTop'] ?? false;
    audioOnly.v = json['audioOnly'] ?? false;
    useHardStopOnExit.v = json['useHardStopOnExit'] ?? false;
    superResolution.v = json['superResolution'] ?? 'off';
    liveBufferSizeMB.v =
        (((json['liveBufferSizeMB'] as num?)?.toInt() ?? 64).clamp(8, maxLiveBufferSizeMB)).toInt();
    enableVolumeNormalization.v = json['enableVolumeNormalization'] ?? false;
    preferHEVC.v = json['preferHEVC'] ?? false;
    enableCdnSpeedTest.v = json['enableCdnSpeedTest'] ?? false;
    portraitFullscreenPolicy.v = json['portraitFullscreenPolicy'] ?? 'landscape';
    roomOrientationOverridesRaw.v = json['roomOrientationOverrides'] ?? '{}';
    portraitAmbientBackdrop.v = json['portraitAmbientBackdrop'] ?? true;
    gravityAutoFullscreen.v = json['gravityAutoFullscreen'] ?? false;
  }

  static Map<String, dynamic> extractConfig(Map<String, dynamic>? rootConfig) {
    final player = rootConfig?['player'] as Map<String, dynamic>? ?? {};
    return {
      'videoFitIndex': player['videoFitIndex'] ?? 0,
      'videoPlayerKey': player['videoPlayerKey'] ?? 'mpv',
      'preferResolution': player['preferResolution'] ?? PlayerConsts.resolutions.first,
      'preferResolutionCellular': player['preferResolutionCellular'] ?? PlayerConsts.resolutions.first,
      'enableCodec': player['enableCodec'] ?? true,
      'playerCompatMode': player['playerCompatMode'] ?? false,
      'customPlayerOutput': player['customPlayerOutput'] ?? false,
      'videoOutputDriver': player['videoOutputDriver'] ?? 'gpu',
      'audioOutputDriver': player['audioOutputDriver'] ?? 'auto',
      'videoHardwareDecoder': player['videoHardwareDecoder'] ?? 'auto',
      'floatPlay': player['floatPlay'] ?? false,
      'windowsPipAlwaysOnTop': player['windowsPipAlwaysOnTop'] ?? false,
      'audioOnly': player['audioOnly'] ?? false,
      'useHardStopOnExit': player['useHardStopOnExit'] ?? false,
      'superResolution': player['superResolution'] ?? 'off',
      'liveBufferSizeMB': (((player['liveBufferSizeMB'] as num?)?.toInt() ?? 64).clamp(8, maxLiveBufferSizeMB)).toInt(),
      'enableVolumeNormalization': player['enableVolumeNormalization'] ?? false,
      'preferHEVC': player['preferHEVC'] ?? false,
      'enableCdnSpeedTest': player['enableCdnSpeedTest'] ?? false,
      'portraitFullscreenPolicy': player['portraitFullscreenPolicy'] ?? 'landscape',
      'roomOrientationOverrides': player['roomOrientationOverrides'] ?? '{}',
      'portraitAmbientBackdrop': player['portraitAmbientBackdrop'] ?? true,
      'gravityAutoFullscreen': player['gravityAutoFullscreen'] ?? false,
    };
  }

  static Map<String, dynamic> mergeConfig(Map<String, dynamic> rootConfig, Map<String, dynamic> updateFields) {
    final player = Map<String, dynamic>.from(rootConfig['player'] ?? {});
    updateFields.forEach((k, v) => player[k] = v);
    rootConfig['player'] = player;
    return rootConfig;
  }
}
