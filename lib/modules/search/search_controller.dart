import 'dart:io';

import 'package:pure_live/common/index.dart';
import 'package:pure_live/common/utils/live_url_tool.dart';
import 'package:pure_live/core/site/douyin/douyin_search.dart';
import 'package:pure_live/modules/search/search_capability.dart';
import 'package:pure_live/modules/search/search_ranking.dart';
import 'package:pure_live/routes/app_navigation.dart';
import 'package:url_launcher/url_launcher.dart';

class SearchController extends GetxController with GetSingleTickerProviderStateMixin {
  late TabController tabController;
  var index = 0.obs;
  final results = <LiveRoom>[].obs;
  final loading = false.obs;
  final loadingMore = false.obs;
  final hasMore = false.obs;
  final searched = false.obs;
  final errorMessage = ''.obs;

  /// 被风控拦截、原生搜索不可用、建议改用网页搜索的平台 id（目前只有抖音
  /// verify_check）。空串表示没有这种情况。
  final webSearchPlatformId = ''.obs;
  final includeOffline = true.obs;
  final sortMode = LiveSearchSortMode.smart.obs;
  final ScrollController scrollController = createPureLiveScrollController();
  bool _isWebView2Available = true;
  int _searchGeneration = 0;
  int _settledTabIndex = 0;
  int _currentPage = 0;
  String _activeKeyword = '';
  final Map<String, LiveRoom> _rawResults = {};
  final Map<String, bool> _hasMoreByPlatform = {};
  final List<Worker> _audienceWorkers = [];
  SearchController() {
    tabController = TabController(length: Sites().availableSites().length + 1, vsync: this);
    tabController.addListener(_handleTabChange);
    scrollController.addListener(_handleSearchScroll);
  }

  void _handleTabChange() {
    if (tabController.indexIsChanging) return;
    final animationValue = tabController.animation?.value ?? tabController.index.toDouble();
    if ((animationValue - tabController.index).abs() > 0.001) return;
    if (_settledTabIndex == tabController.index) return;

    _settledTabIndex = tabController.index;
    index.value = tabController.index;
    if (searched.v) doSearch();
  }

  void _handleSearchScroll() {
    if (!scrollController.hasClients || scrollController.position.extentAfter > 480) return;
    loadMore();
  }

  TextEditingController searchController = TextEditingController();
  String buildSearchUrl(String platform, String keyword) {
    final q = Uri.encodeComponent(keyword);
    switch (platform) {
      case Sites.huyaSite:
        return "https://www.huya.com/search?hsk=$q";
      case Sites.bilibiliSite:
        return "https://search.bilibili.com/live?keyword=$q&from_source=webtop_search&spm_id_from=444.7&search_source=3";
      case Sites.douyuSite:
        return "https://www.douyu.com/search?kw=$q&dyshid=0-ed88b042da9bbc4cf4abc97500021601";
      case Sites.douyinSite:
        return "https://www.douyin.com/search/$q?type=live";
      default:
        return "https://www.baidu.com/s?wd=$q&rsv_spt=1&rsv_iqid=0x84b83a1e077a0c1a&issp=1&f=8&rsv_bp=1&rsv_idx=2&ie=utf-8&tn=baiduhome_pg&rsv_dl=tb_click&rsv_enter=1&rsv_sug3=3&rsv_sug1=2&rsv_sug7=100&rsv_btype=i&prefixsug=12&rsp=0&inputT=1112&rsv_sug4=1287";
    }
  }

  /// 判断是否安装了 WebView2
  Future<bool> isWebView2Installed() async {
    if (!Platform.isWindows) return true;

    try {
      var result64 = await Process.run('reg', [
        'query',
        r'HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
        '/v',
        'pv',
      ]);

      var resultUser = await Process.run('reg', [
        'query',
        r'HKEY_CURRENT_USER\Software\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}',
        '/v',
        'pv',
      ]);

      if ((result64.exitCode == 0 && result64.stdout.toString().contains('REG_SZ')) ||
          (resultUser.exitCode == 0 && resultUser.stdout.toString().contains('REG_SZ'))) {
        return true;
      }
    } catch (e) {
      debugPrint("检测 WebView2 失败: $e");
    }
    return false;
  }

  Future<void> doSearch() async {
    final keyword = searchController.text.trim();
    if (keyword.isEmpty) {
      ToastUtil.show(i18n("please_input_keyword"));
      return;
    }
    // 输入的是直播间链接（含分享短链）时直接跳转该直播间，不走关键词搜索。
    if (await _openRoomFromLink(keyword)) return;
    FocusManager.instance.primaryFocus?.unfocus();
    if (scrollController.hasClients) scrollController.jumpTo(0);
    final generation = ++_searchGeneration;
    _activeKeyword = keyword;
    _currentPage = 0;
    loading.v = true;
    loadingMore.v = false;
    hasMore.v = false;
    searched.v = true;
    errorMessage.v = '';
    webSearchPlatformId.v = '';
    _rawResults.clear();
    _hasMoreByPlatform.clear();
    results.clear();

    await _searchPage(keyword: keyword, page: 1, generation: generation, append: false);
  }

  /// 输入包含直播间链接时解析并直接打开该直播间（未开播也可进入，播放页会显示状态）。
  /// 返回是否已按链接处理；解析失败或不是链接则回退关键词搜索。
  Future<bool> _openRoomFromLink(String text) async {
    List<String> parsed;
    try {
      parsed = await LiveUrlTool.parseLiveUrl(text);
    } catch (_) {
      return false;
    }
    if (parsed.length < 2 || parsed.first.isEmpty) return false;
    FocusManager.instance.primaryFocus?.unfocus();
    AppNavigator.toLiveRoomDetail(
      liveRoom: LiveRoom(
        roomId: parsed.first,
        platform: parsed[1],
        title: '',
        cover: '',
        nick: '',
        watching: '',
        avatar: '',
        area: '',
        liveStatus: LiveStatus.live,
        status: true,
        data: '',
        danmakuData: '',
      ),
    );
    return true;
  }

  Future<void> loadMore() async {
    if (loading.v || loadingMore.v || !hasMore.v || _activeKeyword.isEmpty) return;
    final generation = _searchGeneration;
    loadingMore.v = true;
    await _searchPage(keyword: _activeKeyword, page: _currentPage + 1, generation: generation, append: true);
  }

  Future<void> _searchPage({
    required String keyword,
    required int page,
    required int generation,
    required bool append,
  }) async {
    final sites = Sites().availableSites();
    final selectedSites = index.v == 0 ? sites : (index.v <= sites.length ? [sites[index.v - 1]] : <Site>[]);
    if (!append) {
      for (final site in selectedSites) {
        final capability = LiveSearchCapabilities.forPlatform(site.id);
        _hasMoreByPlatform[site.id] = capability.supportsNativeSearch;
      }
    }
    final searchableSites = selectedSites.where((site) {
      final capability = LiveSearchCapabilities.forPlatform(site.id);
      return capability.supportsNativeSearch && (!append || (_hasMoreByPlatform[site.id] ?? true));
    }).toList();

    if (searchableSites.isEmpty) {
      if (generation != _searchGeneration) return;
      if (selectedSites.length == 1 &&
          !LiveSearchCapabilities.forPlatform(selectedSites.single.id).supportsNativeSearch) {
        errorMessage.v = i18n('search_web_only_platform', args: {'site': selectedSites.single.name});
      }
      _applyFiltersAndSort();
      hasMore.v = false;
      loading.v = false;
      loadingMore.v = false;
      return;
    }

    final batches = await Future.wait(
      searchableSites.map((site) async {
        try {
          final rooms = await site.liveSite.searchRooms(keyword, page: page, pageSize: 20);
          return _SiteSearchBatch(site: site, rooms: rooms);
        } on DouyinSearchVerifyCheckException catch (error) {
          debugPrint('Native search blocked by verify_check for ${site.id}: $error');
          return _SiteSearchBatch(site: site, rooms: const [], failed: true, verifyBlocked: true);
        } on DouyinSearchLoginRequiredException catch (error) {
          // 抖音从 2026-12 起搜索必须登录：空列表会让人以为房间不存在，
          // 这里单独标记，界面给出「去登录」提示而不是「没有结果」。
          debugPrint('Native search requires login for ${site.id}: $error');
          return _SiteSearchBatch(site: site, rooms: const [], failed: true, loginRequired: true);
        } catch (error) {
          debugPrint('Native search failed for ${site.id}: $error');
          return _SiteSearchBatch(site: site, rooms: const [], failed: true);
        }
      }),
    );
    if (generation != _searchGeneration) return;

    final failures = <String>[];
    final loginRequiredSites = <String>[];
    final verifyBlockedSites = <String>[];
    for (final batch in batches) {
      final capability = LiveSearchCapabilities.forPlatform(batch.site.id);
      final beforeCount = _rawResults.length;
      for (final room in batch.rooms) {
        _rawResults[_roomKey(room)] = room;
      }
      final addedCount = _rawResults.length - beforeCount;
      if (batch.failed) failures.add(batch.site.name);
      if (batch.loginRequired) loginRequiredSites.add(batch.site.name);
      if (batch.verifyBlocked) {
        verifyBlockedSites.add(batch.site.id);
        webSearchPlatformId.v = batch.site.id;
      }
      _hasMoreByPlatform[batch.site.id] =
          !batch.failed && capability.supportsPagination && batch.rooms.isNotEmpty && addedCount > 0;
    }

    _applyFiltersAndSort();
    _currentPage = page;
    hasMore.v = selectedSites.any((site) => _hasMoreByPlatform[site.id] ?? false);
    if (verifyBlockedSites.isNotEmpty) {
      // 风控拦截（缺签名）：原生接口拿不到数据，引导去网页搜索
      errorMessage.v = i18n('douyin_search_risk_blocked');
    } else if (loginRequiredSites.isNotEmpty) {
      // 登录校验比「部分平台失败」更具体，优先展示
      errorMessage.v = i18n('douyin_search_need_login');
    } else if (failures.isNotEmpty) {
      errorMessage.v = i18n('search_partial_failure', args: {'sites': failures.join('、')});
    } else {
      errorMessage.v = '';
    }
    loading.v = false;
    loadingMore.v = false;
  }

  String _roomKey(LiveRoom room) {
    final platform = room.platform?.trim().toLowerCase() ?? 'unknown';
    final roomId = room.roomId?.trim() ?? '';
    if (roomId.isNotEmpty) return '$platform:$roomId';
    return '$platform:${room.nick?.trim()}:${room.title?.trim()}';
  }

  bool get hasFilteredOfflineResults => _rawResults.isNotEmpty && results.isEmpty && !includeOffline.v;

  void _applyFiltersAndSort() {
    final platformOrder = Sites().availableSites().map((site) => site.id).toList();
    results.assignAll(
      LiveSearchRanking.apply(
        rooms: _rawResults.values,
        mode: sortMode.v,
        includeOffline: includeOffline.v,
        platformOrder: platformOrder,
        audienceValue: _audienceValue,
      ),
    );
  }

  void setIncludeOffline(bool value) {
    includeOffline.v = value;
    _applyFiltersAndSort();
  }

  void setSortMode(LiveSearchSortMode value) {
    sortMode.v = value;
    _applyFiltersAndSort();
  }

  String get capabilityText {
    final sites = Sites().availableSites();
    if (index.v > 0 && index.v <= sites.length) {
      final site = sites[index.v - 1];
      final capability = LiveSearchCapabilities.forPlatform(site.id);
      return switch (capability.coverage) {
        NativeSearchCoverage.liveAndOffline => i18n('search_coverage_live_and_offline', args: {'site': site.name}),
        NativeSearchCoverage.liveOnly => i18n('search_coverage_live_only', args: {'site': site.name}),
        NativeSearchCoverage.localChannels => i18n('search_coverage_local', args: {'site': site.name}),
        NativeSearchCoverage.webOnly => i18n('search_coverage_web_only', args: {'site': site.name}),
      };
    }

    final nativeCount = sites.where((site) => LiveSearchCapabilities.forPlatform(site.id).supportsNativeSearch).length;
    final webOnlySites = sites
        .where((site) => !LiveSearchCapabilities.forPlatform(site.id).supportsNativeSearch)
        .map((site) => site.name)
        .join('、');
    return i18n(
      webOnlySites.isEmpty ? 'search_coverage_all_native' : 'search_coverage_all',
      args: {'native': '$nativeCount', 'total': '${sites.length}', 'sites': webOnlySites},
    );
  }

  int _audienceValue(LiveRoom room) {
    final app = SettingsService.to.app;
    return room.audienceSortValue(
      preferRealOnline: app.preferRealOnlineCounts.v,
      platformEnabled: app.isRealOnlineEnabledFor(room.platform),
    );
  }

  Future<void> openWebSearch({String? platformId}) async {
    // platformId 用于「全部」页签下的定向兜底（如抖音风控拦截时只搜抖音网页）。
    // 未显式指定时，若本轮搜索有平台被风控拦截，就直接搜那个平台。
    platformId ??= webSearchPlatformId.v.isEmpty ? null : webSearchPlatformId.v;
    final sites = Sites().availableSites();
    Site? site;
    if (platformId != null) {
      for (final candidate in sites) {
        if (candidate.id == platformId) {
          site = candidate;
          break;
        }
      }
    } else if (index.v != 0 && index.v <= sites.length) {
      site = sites[index.v - 1];
    }
    if (site == null) {
      ToastUtil.show(i18n('select_platform_for_web_search'));
      return;
    }
    final url = buildSearchUrl(site.id, searchController.text.trim());
    // 应用内 WebSearchPage：WebView 打开搜索页，识别到直播间链接可回跳应用内播放。
    // Linux 无 WebView 支持时回退外部浏览器。
    if (Platform.isLinux) {
      final opened = await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
      if (!opened) ToastUtil.show(i18n('external_browser_not_opened'));
      return;
    }
    if (Platform.isWindows && !_isWebView2Available) {
      showWebView2MissingDialog();
      return;
    }
    Get.toNamed(RoutePath.kWebSearch, arguments: {'url': url, 'platform': site.id, 'keyword': searchController.text.trim()});
  }

  void showWebView2MissingDialog() {
    Get.dialog(
      Builder(
        builder: (BuildContext dialogContext) {
          return AlertDialog(
            title: Row(
              children: [
                Icon(Icons.report_problem_rounded, color: Theme.of(dialogContext).colorScheme.error),
                const SizedBox(width: 8),
                Text(i18n("webview2_missing_title")),
              ],
            ),
            content: Text(i18n("webview2_missing_content"), style: const TextStyle(height: 1.4)),
            actions: [
              TextButton(onPressed: () => Navigator.of(dialogContext).pop(), child: Text(i18n("cancel"))),
              ElevatedButton(
                onPressed: () async {
                  Navigator.of(dialogContext).pop();
                  final url = Uri.parse('https://developer.microsoft.com/zh-cn/microsoft-edge/webview2/?form=MA13LH');
                  if (await canLaunchUrl(url)) {
                    await launchUrl(url, mode: LaunchMode.externalApplication);
                  } else {
                    ToastUtil.show(i18n("webview2_open_error"));
                  }
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: Theme.of(dialogContext).colorScheme.primary,
                  foregroundColor: Theme.of(dialogContext).colorScheme.onPrimary,
                ),
                child: Text(i18n("confirm")),
              ),
            ],
          );
        },
      ),
      barrierDismissible: false,
    );
  }

  @override
  void onInit() {
    super.onInit();
    _audienceWorkers.add(ever(SettingsService.to.app.preferRealOnlineCounts, (_) => _applyFiltersAndSort()));
    _audienceWorkers.add(ever(SettingsService.to.app.realOnlinePlatforms, (_) => _applyFiltersAndSort()));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (Platform.isWindows) {
        _isWebView2Available = await isWebView2Installed();
        if (!_isWebView2Available) {
          showWebView2MissingDialog();
        }
      }
    });
  }

  @override
  void onClose() {
    _searchGeneration++;
    tabController.removeListener(_handleTabChange);
    tabController.dispose();
    scrollController
      ..removeListener(_handleSearchScroll)
      ..dispose();
    searchController.dispose();
    for (final worker in _audienceWorkers) {
      worker.dispose();
    }
    super.onClose();
  }
}

class _SiteSearchBatch {
  const _SiteSearchBatch({
    required this.site,
    required this.rooms,
    this.failed = false,
    this.loginRequired = false,
    this.verifyBlocked = false,
  });

  final Site site;
  final List<LiveRoom> rooms;
  final bool failed;

  /// 接口明确要求登录（如抖音 2483）：不是「没搜到」，要单独提示。
  final bool loginRequired;

  /// 接口被风控校验拦截（抖音 verify_check，缺签名）：原生搜索拿不到数据，
  /// 只能引导用户走网页搜索。
  final bool verifyBlocked;
}
