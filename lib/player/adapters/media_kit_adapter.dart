import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:rxdart/rxdart.dart';

import '../core/frame_sync/frame_signature.dart';
import '../models/player_state.dart';
import '../models/player_exception.dart';
import '../models/player_error_type.dart';

import 'package:pure_live/common/index.dart';

import '../interface/unified_player_interface.dart';
import '../utils/shader_utils.dart';

import 'package:media_kit_video/media_kit_video.dart';
import 'package:media_kit/media_kit.dart' hide PlayerState;

class MediaKitAdapter implements UnifiedPlayer {
  late final Player _player;

  late final VideoController _controller;

  bool _initialized = false;

  bool _disposed = false;

  bool _listenerBound = false;

  String? _currentUrl;

  bool _isAudioOnly = false;

  // =========================
  // subjects
  // =========================

  final _stateSubject = BehaviorSubject<PlayerState>.seeded(PlayerState.idle);

  final _playingSubject = BehaviorSubject<bool>.seeded(false);

  final _loadingSubject = BehaviorSubject<bool>.seeded(false);

  final _errorSubject = PublishSubject<PlayerException>();

  final _completeSubject = BehaviorSubject<bool>.seeded(false);

  final _widthSubject = BehaviorSubject<int?>.seeded(null);

  final _heightSubject = BehaviorSubject<int?>.seeded(null);

  // =========================
  // subscriptions
  // =========================

  final List<StreamSubscription> _subscriptions = [];

  StreamSubscription? _playingSub;

  StreamSubscription? _bufferingSub;

  StreamSubscription? _widthSub;

  StreamSubscription? _heightSub;

  StreamSubscription? _completeSub;

  StreamSubscription? _errorSub;

  // mpv 启动阶段的可恢复错误（解码器/VO 初始化瞬态失败后内核自动回退继续播）
  // 采用延迟确认：到期仍未恢复播放才真正上报。
  Timer? _transientErrorTimer;

  PlayerException? _pendingTransientError;

  // =========================
  // init
  // =========================

  @override
  Future<void> init({bool audioOnly = false}) async {
    if (_initialized) return;
    _isAudioOnly = audioOnly;
    _disposed = false;

    _listenerBound = false;

    _currentUrl = null;

    try {
      _stateSubject.add(PlayerState.initializing);

      _player = Player();

      if (_player.platform is NativePlayer) {
        final native = _player.platform as dynamic;

        await native.setProperty('force-seekable', 'yes');

        await native.setProperty('protocol_whitelist', 'httpproxy,udp,rtp,tcp,tls,data,file,http,https,crypto');

        await native.setProperty('demuxer-lavf-probsize', '2097152');

        // 恢复 1.1.1 的探测/超时配置：过短的 analyzeduration 对斗鱼 http-flv 流
        // 解析不稳（纯音频偶发重复片段），1.1.1 使用 10s 探测 + 30s 网络超时。
        await native.setProperty('demuxer-lavf-analyzeduration', '10');

        await native.setProperty('network-timeout', '30');

        if (SettingsService.to.player.customPlayerOutput.v) {
          await native.setProperty('ao', SettingsService.to.player.audioOutputDriver.v);
        }

        if (SettingsService.to.proxy.enableProxy.v && SettingsService.to.proxy.proxyHost.v.isNotEmpty) {
          final proxyUrl = "http://${SettingsService.to.proxy.proxyHost.v}:${SettingsService.to.proxy.proxyPort.v}";

          await native.setProperty('http-proxy', proxyUrl);
        }

        if (PlatformUtils.isMacOS) {
          await native.setProperty('hwdec', 'no');
        }
      }

      // 画质增强（直播缓冲 / 音量均衡 / Anime4K 超分），仅 mpv 内核
      await _applyMpvEnhancements();

      _bindEnhancementListeners();

      // =========================
      // controller
      // =========================
      //  根据是否为纯音频，选择不同的控制器配置
      _controller = audioOnly
          ? VideoController(
              _player,
              configuration: const VideoControllerConfiguration(
                vo: 'null',
                hwdec: 'no',
                enableHardwareAcceleration: false,
              ),
            )
          : SettingsService.to.player.playerCompatMode.v
          ? VideoController(
              _player,
              configuration: const VideoControllerConfiguration(vo: 'mediacodec_embed', hwdec: 'mediacodec'),
            )
          : SettingsService.to.player.customPlayerOutput.v
          ? VideoController(
              _player,
              configuration: VideoControllerConfiguration(
                vo: SettingsService.to.player.videoOutputDriver.v,
                hwdec: PlatformUtils.isMacOS ? 'no' : SettingsService.to.player.videoHardwareDecoder.v,
                enableHardwareAcceleration: !PlatformUtils.isMacOS,
              ),
            )
          : VideoController(
              _player,
              configuration: VideoControllerConfiguration(
                enableHardwareAcceleration: PlatformUtils.isMacOS ? false : SettingsService.to.player.enableCodec.v,
                hwdec: PlatformUtils.isMacOS ? 'no' : null,
                androidAttachSurfaceAfterVideoParameters: false,
              ),
            );

      // 2. 下发底层 MPV 内核配置（必须紧跟在 Controller 创建之后）
      if (audioOnly) {
        await applyAudioOnlySettings();
      }

      await _bindListeners();

      _initialized = true;

      _stateSubject.add(PlayerState.initialized);
    } catch (e, s) {
      final exception = PlayerException(
        message: 'MediaKit init failed',
        type: PlayerErrorType.initialization,
        error: e,
        stackTrace: s,
      );

      _safeAddError(exception);

      throw exception;
    }
  }

  // =========================
  // datasource
  // =========================

  @override
  Future<void> setDataSource(
    String url,
    List<String> playUrls,
    Map<String, String> headers, {
    LiveRoom? room,
    bool audioOnly = false,
  }) async {
    if (_disposed) return;

    if (_currentUrl == url && isPlayingNow) {
      return;
    }
    _isAudioOnly = audioOnly;
    _currentUrl = url;

    // 新播放会话开始：上一次会话挂起的瞬态错误不再对本次上报
    _discardTransientError();

    try {
      _loadingSubject.add(true);

      _stateSubject.add(PlayerState.preparing);

      _completeSubject.add(false);

      _widthSubject.add(null);

      _heightSubject.add(null);

      await _player.open(Media(url, httpHeaders: headers), play: true);

      _stateSubject.add(PlayerState.ready);

      if (PlatformUtils.isMobile) {
        await setVolume(1.0);
      } else {
        final targetVolume = room?.getSavedVolume() ?? 1.0;
        await setVolume(targetVolume);
      }
    } catch (e, s) {
      final exception = PlayerException(
        message: 'Media open failed',
        type: PlayerErrorType.source,
        error: e,
        stackTrace: s,
      );

      _safeAddError(exception);

      _stateSubject.add(PlayerState.error);

      throw exception;
    } finally {
      if (!_disposed) {
        _loadingSubject.add(false);
      }
    }
  }

  // =========================
  // listeners
  // =========================

  Future<void> _bindListeners() async {
    if (_listenerBound) return;

    _listenerBound = true;

    await _cancelAllSubscriptions();

    // =========================
    // playing
    // =========================

    _playingSub = _player.stream.playing.listen(
      (playing) {
        if (_disposed) return;

        // 内核播放态的原始翻转点（含 mpv 自行暂停/缓存暂停）
        debugPrint('[PauseTrace] mediaKit.playing -> $playing loading=${_loadingSubject.value}');

        _playingSubject.add(playing);

        // 播放已实际恢复：启动阶段挂起的瞬态错误不再上报（mpv 内核已自行回退）
        if (playing) {
          _discardTransientError();
        }

        if (!_loadingSubject.value) {
          _stateSubject.add(playing ? PlayerState.playing : PlayerState.paused);
        }
      },
      onError: (e, s) {
        _emitError(e, s, PlayerErrorType.native);
      },
    );

    // =========================
    // buffering
    // =========================

    _bufferingSub = _player.stream.buffering.listen(
      (loading) {
        if (_disposed) return;

        debugPrint('[PauseTrace] mediaKit.buffering -> $loading');

        _loadingSubject.add(loading);

        if (loading) {
          _stateSubject.add(PlayerState.buffering);
        } else {
          _stateSubject.add(_playingSubject.value ? PlayerState.playing : PlayerState.paused);
        }
      },
      onError: (e, s) {
        _emitError(e, s, PlayerErrorType.native);
      },
    );

    // =========================
    // width
    // =========================

    _widthSub = _player.stream.width.listen((val) {
      if (_disposed) return;

      _widthSubject.add(val);
    });

    // =========================
    // height
    // =========================

    _heightSub = _player.stream.height.listen((val) {
      if (_disposed) return;

      _heightSubject.add(val);
    });

    // =========================
    // completed
    // =========================

    _completeSub = _player.stream.completed.listen(
      (completed) {
        if (_disposed) return;

        if (!completed) return;

        _completeSubject.add(true);

        _stateSubject.add(PlayerState.completed);
      },
      onError: (e, s) {
        _emitError(e, s, PlayerErrorType.native);
      },
    );

    // =========================
    // error
    // =========================

    _errorSub = _player.stream.error.distinct().listen((error) {
      if (_disposed) return;

      final type = _mapErrorType(error.toString());

      _scheduleTransientError(PlayerException(message: error.toString(), type: type));
    });

    // =========================
    // collect
    // =========================

    _subscriptions.addAll([_playingSub!, _bufferingSub!, _widthSub!, _heightSub!, _completeSub!, _errorSub!]);
  }

  // =========================
  // cancel subscriptions
  // =========================

  Future<void> _cancelAllSubscriptions() async {
    for (final sub in _subscriptions) {
      await sub.cancel();
    }

    _subscriptions.clear();

    _playingSub = null;
    _bufferingSub = null;
    _widthSub = null;
    _heightSub = null;
    _completeSub = null;
    _errorSub = null;

    for (final sub in _enhancementSubs) {
      await sub.cancel();
    }
    _enhancementSubs.clear();
  }

  // =========================
  // 画质增强（仅 mpv 内核）
  // =========================

  final List<StreamSubscription> _enhancementSubs = [];

  void _bindEnhancementListeners() {
    final player = SettingsService.to.player;
    // 设置变更即时生效：超分/缓冲/音量均衡任一变化都重新下发整组属性
    _enhancementSubs.addAll([
      player.superResolution.listen((_) => _applyMpvEnhancements()),
      player.liveBufferSizeMB.listen((_) => _applyMpvEnhancements()),
      player.enableVolumeNormalization.listen((_) => _applyMpvEnhancements()),
    ]);
  }


  Future<void> _applyMpvEnhancements() async {
    if (_disposed) return;
    if (_player.platform is! NativePlayer) return;
    final native = _player.platform as dynamic;
    try {
      // 直播缓冲：预读缓冲放大抗抖动（越大延迟越高），回退缓冲清零（直播无需回看）
      final bufferMB = SettingsService.to.player.liveBufferSizeMB.v;
      await native.setProperty('demuxer-max-bytes', (bufferMB * 2 * 1024 * 1024).toString());
      await native.setProperty('demuxer-max-back-bytes', '0');

      // 音量均衡 + 音量增强：统一走 _syncAf 组合（loudnorm / alimiter 共存），
      // 这里只负责触发同步；boost 增益由 setVolume 维护
      await _syncAf(_boostVolumeActive);

      // Anime4K 超分（纯音频模式无画面，跳过）
      final mode = SettingsService.to.player.superResolution.v;
      if (!_isAudioOnly && (mode == 'quality' || mode == 'efficiency')) {
        final paths = await ShaderUtils.shaderPathsFor(mode);
        if (paths != null && paths.isNotEmpty) {
          await native.command([
            'change-list',
            'glsl-shaders',
            'set',
            paths.join(ShaderUtils.listSeparator),
          ]);
        }
      } else {
        await native.command(['change-list', 'glsl-shaders', 'clr', '']);
      }
    } catch (_) {
      // 属性下发失败不影响播放
    }
  }

  // =========================
  // transient error confirm
  // =========================

  /// mpv 在直播流启动阶段常报可恢复错误（如硬件解码器/VO 初始化瞬态失败，
  /// 内核自动回退软解后声音先出、画面稍后跟上）。立即上报会误弹"解码失败"
  /// 提示并触发无谓的内核回退。这里延迟确认：到期仍未恢复播放才上报。
  void _scheduleTransientError(PlayerException exception) {
    _pendingTransientError = exception;
    _transientErrorTimer?.cancel();
    _transientErrorTimer = Timer(const Duration(milliseconds: 2500), () {
      _transientErrorTimer = null;
      if (_disposed) return;
      final pending = _pendingTransientError;
      _pendingTransientError = null;
      if (pending == null) return;
      _safeAddError(pending);
      _stateSubject.add(PlayerState.error);
    });
  }

  /// 播放已实际恢复，丢弃挂起的瞬态错误
  void _discardTransientError() {
    _pendingTransientError = null;
    _transientErrorTimer?.cancel();
    _transientErrorTimer = null;
  }

  // =========================
  // emit error
  // =========================

  void _emitError(Object error, StackTrace stackTrace, PlayerErrorType type) {
    if (_disposed) return;

    _safeAddError(PlayerException(message: error.toString(), type: type, error: error, stackTrace: stackTrace));

    _stateSubject.add(PlayerState.error);
  }

  void _safeAddError(PlayerException exception) {
    if (_disposed) return;

    if (_errorSubject.isClosed) return;

    _errorSubject.add(exception);
  }

  // =========================
  // error type
  // =========================

  PlayerErrorType _mapErrorType(String error) {
    final lower = error.toLowerCase();

    if (lower.contains('network') || lower.contains('timeout') || lower.contains('io')) {
      return PlayerErrorType.network;
    }

    if (lower.contains('codec') || lower.contains('mediacodec') || lower.contains('decode')) {
      return PlayerErrorType.codec;
    }

    if (lower.contains('404') || lower.contains('source') || lower.contains('open')) {
      return PlayerErrorType.source;
    }

    if (lower.contains('surface') || lower.contains('texture')) {
      return PlayerErrorType.texture;
    }

    return PlayerErrorType.native;
  }

  // =========================
  // widget
  // =========================

  @override
  Widget getVideoWidget() {
    if (_isAudioOnly) {
      return const SizedBox.shrink();
    }
    return RepaintBoundary(
      child: Video(
        controller: _controller,
        controls: NoVideoControls,
        // 纹理缩放滤镜默认 low(双线性最差档)，非 1:1 显示时发糊；
        // 提到 medium 让放大显示的直播画面更锐利
        filterQuality: FilterQuality.medium,
        pauseUponEnteringBackgroundMode: !SettingsService.to.app.enableBackgroundPlay.v,
        resumeUponEnteringForegroundMode: !SettingsService.to.app.enableBackgroundPlay.v,
      ),
    );
  }

  // =========================
  // play
  // =========================

  @override
  Future<void> play() async {
    debugPrint('[PauseTrace] mediaKit.play()');
    await _player.play();
  }

  @override
  Future<void> pause() async {
    debugPrint('[PauseTrace] mediaKit.pause()');
    await _player.pause();
  }

  @override
  Future<void> stop() async {
    debugPrint('[PauseTrace] mediaKit.stop()');
    await _player.pause();

    // 不 seek(Duration.zero)：直播流没有"开头"可回，对已 EOS 的流 seek 会让
    // mpv 反复 flush 解码器并等待网络（2026-10-11 斗鱼实测：断流后退出房间，
    // close 链路走到这里再 dispose，isolate 直接卡死、页面关不掉）。
    _stateSubject.add(PlayerState.stopped);
  }

  @override
  Future<void> softStop() async {
    debugPrint('[PauseTrace] mediaKit.softStop()');
    await _player.setVolume(0.0);

    await _player.pause();
  }

  @override
  Future<void> setVolume(double volume) async {
    // mpv volume 属性恒 ≤100（三次方曲线直接 >100 必然硬削波）；
    // >1.0 的增益挪进 af 链 alimiter（level_in 放大 + 0dBFS 限幅防爆）。
    final boostVolume = volume > 1.0 + 1e-6 ? volume : null;
    await _syncAf(boostVolume);
    final vol = (volume * 100).clamp(0.0, 100.0);
    await _player.setVolume(vol);
  }

  /// 当前 af 链上生效的 boost 增益音量（null = 无增益）。用于与音量均衡开关组合。
  double? _boostVolumeActive;

  /// 统一 af 写入点：音量均衡开关（loudnorm）与音量增强（alimiter）组合。
  /// 值未变化时跳过——拖动音量时增益连续变化，重建滤镜链开销偏大。
  Future<void> _syncAf(double? boostVolume) async {
    final normalize = SettingsService.to.player.enableVolumeNormalization.v;
    final parts = <String>[
      if (normalize) 'loudnorm=I=-16:LRA=11:TP=-1.5',
      if (boostVolume != null) _volumeBoostAf(boostVolume)!,
    ];
    final af = parts.join(',');
    if (af == _currentAfValue) return;
    _currentAfValue = af;
    _boostVolumeActive = boostVolume;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('af', af);
    } catch (e) {
      debugPrint('[MediaKit] set af($af) failed: $e');
    }
  }

  String _currentAfValue = '';

  /// [volume] > 1.0 时返回防削波的增益滤镜串，否则返回 null。
  /// level=0 关闭 alimiter 的自动电平（不做归一化），limit=1 即 0dBFS。
  /// 增益按 mpv 原三次方曲线换算（gain = v³），听感与原生音量一致只是不破音。
  static String? _volumeBoostAf(double volume) {
    if (volume <= 1.0) return null;
    final db = (60 * math.log(volume) / math.ln10 * 2).round() / 2;
    final gain = math.pow(10, db / 20).toDouble();
    return 'alimiter=level_in=${gain.toStringAsFixed(3)}:limit=1:level=0';
  }

  /// 是否以纯音频模式初始化完成（副音轨复用时用来判断能否直接接着用）。
  bool get audioInited => _initialized && _isAudioOnly;

  /// 运行时开关视频轨解码。
  ///
  /// 注意：mpv 在 `video=no` 之后再恢复（`yes`）并不能可靠地重新选轨，
  /// 会出现"有声音没画面"，所以副音轨现在**始终开着视频解码**（用的最低清晰度，
  /// 开销很小），只在需要时把画面组件渲染出来。此方法保留给"明确要关闭"的场景。
  Future<void> setVideoDecodingEnabled(bool enabled) async {
    if (!_initialized) return;
    final platform = _player.platform;
    if (platform is! NativePlayer) return;
    try {
      await platform.setProperty('vid', enabled ? 'auto' : 'no');
      await platform.setProperty('video', enabled ? 'auto' : 'no');
    } catch (_) {}
  }

  /// 抓取当前画面并归一化成 128×72 灰度（副音轨自动对齐用）。
  ///
  /// 返回 null 表示当前没有可用画面：未起播 / 纯音频会话 / 取帧失败。
  /// 原始像素走 mpv 的 `screenshot-raw`（BGRA）而不是 JPEG —— 省掉一次编码
  /// 加解码；stride 由字节总数反推（硬件解码的 surface 常带行对齐填充，
  /// 不能假定等于 width * 4）。
  Future<Uint8List?> captureGrayFrame() async {
    if (!_initialized || _disposed) return null;
    try {
      final params = _player.state.videoParams;
      var w = params.dw ?? 0;
      var h = params.dh ?? 0;
      final rotate = params.rotate ?? 0;
      if (rotate == 90 || rotate == 270) {
        final t = w;
        w = h;
        h = t;
      }
      if (w <= 0 || h <= 0) return null;

      final bytes = await _player.screenshot(format: null);
      if (bytes == null || bytes.isEmpty) return null;
      final stride = bytes.length ~/ h;
      if (stride < w * 4) return null;
      return FrameSignature.grayFromBgra(bytes, srcWidth: w, srcHeight: h, stride: stride);
    } catch (e) {
      debugPrint('[FrameSync] screenshot failed: $e');
      return null;
    }
  }

  // =========================
  // applyAudioOnlySettings
  // =========================

  Future<void> applyAudioOnlySettings() async {
    final native = _player.platform as dynamic;
    await native.setProperty('vid', 'no');
    await native.setProperty('video', 'no');
    await native.setProperty('vo', 'null');
    await native.setProperty('hwdec', 'no');
    await native.setProperty('audio-display', 'no');
  }

  // =========================
  // dispose
  // =========================

  @override
  Future<void> hardDispose() async {
    if (_disposed) return;

    _disposed = true;

    _discardTransientError();

    _initialized = false;

    _listenerBound = false;

    await _cancelAllSubscriptions();

    try {
      await _player.stop();
    } catch (_) {}

    await Future.delayed(const Duration(milliseconds: 300));

    try {
      await _player.dispose();
    } catch (_) {}

    await Future.wait([
      _stateSubject.close(),
      _playingSubject.close(),
      _loadingSubject.close(),
      _errorSubject.close(),
      _completeSubject.close(),
      _widthSubject.close(),
      _heightSubject.close(),
    ]);
  }

  // =========================
  // getter
  // =========================

  @override
  bool get isInitialized => _initialized;

  @override
  bool get isPlayingNow => _playingSubject.value;

  @override
  int? get videoWidth => _widthSubject.value;

  @override
  int? get videoHeight => _heightSubject.value;

  @override
  int? get audioBitrateKbps => _player.state.audioBitrate?.toInt();

  @override
  bool get isReusable => false;

  @override
  Stream<PlayerState> get onStateChanged => _stateSubject.stream;

  @override
  Stream<bool> get onPlaying => _playingSubject.stream;

  @override
  Stream<PlayerException> get onError => _errorSubject.stream;

  @override
  Stream<bool> get onLoading => _loadingSubject.stream;

  @override
  Stream<bool> get onComplete => _completeSubject.stream;

  @override
  Stream<int?> get width => _widthSubject.stream;

  @override
  Stream<int?> get height => _heightSubject.stream;
}
