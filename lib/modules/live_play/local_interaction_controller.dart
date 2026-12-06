import 'package:pure_live/common/index.dart';

class LocalGift {
  const LocalGift({
    required this.id,
    required this.nameKey,
    required this.emoji,
    required this.price,
    required this.color,
    this.effect = 'ticker',
    this.anim = 'float',
  });

  final String id;
  final String nameKey;
  final String emoji;
  final int price;
  final LiveMessageColor color;

  /// 卡片样式：ticker 小卡 / full 大横幅（历史字段，兼容旧数据）。
  final String effect;

  /// 动画类型：float 上浮粒子 / launch 升空 / fly 横穿 / full 全屏大字报。
  final String anim;
}

class LocalPlatformPack {
  const LocalPlatformPack({
    required this.id,
    required this.name,
    required this.currencyKey,
    required this.levelKey,
    required this.accentColor,
    required this.badge,
  });

  final String id;
  final String name;
  final String currencyKey;
  final String levelKey;
  final Color accentColor;
  final String badge;
}

class LocalInteractionController extends GetxController {
  final RxBool enabled = hiveBool('localInteraction.enabled', true);
  final RxString userName = hiveString('localInteraction.userName', 'Focus Live');
  final RxString selectedTitle = hiveString('localInteraction.title', 'listener');
  final RxBool showAsDanmaku = hiveBool('localInteraction.showAsDanmaku', true);
  final RxBool showPlatformBadge = hiveBool('localInteraction.showPlatformBadge', true);
  final RxBool showLevelBadge = hiveBool('localInteraction.showLevelBadge', true);
  final RxBool enableGiftEffects = hiveBool('localInteraction.enableGiftEffects', true);
  final RxString previewPlatform = hiveString('localInteraction.previewPlatform', Sites.bilibiliSite);
  final RxInt coins = hiveInt('localInteraction.coins', 1000);
  final RxInt experience = hiveInt('localInteraction.experience', 0);
  final RxList<String> history = hiveStringList('localInteraction.history', const []);

  static const gifts = <LocalGift>[
    LocalGift(id: 'heart', nameKey: 'local_gift_heart', emoji: '💗', price: 10, color: LiveMessageColor(255, 105, 180)),
    LocalGift(
      id: 'flower',
      nameKey: 'local_gift_flower',
      emoji: '🌸',
      price: 50,
      color: LiveMessageColor(255, 128, 171),
    ),
    LocalGift(
      id: 'rocket',
      nameKey: 'local_gift_rocket',
      emoji: '🚀',
      price: 500,
      color: LiveMessageColor(255, 165, 0),
      anim: 'launch',
    ),
    LocalGift(
      id: 'castle',
      nameKey: 'local_gift_castle',
      emoji: '🏰',
      price: 2000,
      color: LiveMessageColor(138, 43, 226),
      anim: 'full',
    ),
  ];

  static const platformPacks = <LocalPlatformPack>[
    LocalPlatformPack(
      id: Sites.bilibiliSite,
      name: '哔哩哔哩',
      currencyKey: 'local_currency_bili',
      levelKey: 'local_level_bili',
      accentColor: Color(0xFF00AEEC),
      badge: '📺',
    ),
    LocalPlatformPack(
      id: Sites.douyuSite,
      name: '斗鱼',
      currencyKey: 'local_currency_douyu',
      levelKey: 'local_level_douyu',
      accentColor: Color(0xFFFF6A00),
      badge: '🐟',
    ),
    LocalPlatformPack(
      id: Sites.huyaSite,
      name: '虎牙',
      currencyKey: 'local_currency_huya',
      levelKey: 'local_level_huya',
      accentColor: Color(0xFFFF9800),
      badge: '🐯',
    ),
    LocalPlatformPack(
      id: Sites.douyinSite,
      name: '抖音',
      currencyKey: 'local_currency_douyin',
      levelKey: 'local_level_douyin',
      accentColor: Color(0xFFFE2C55),
      badge: '🎵',
    ),
    LocalPlatformPack(
      id: Sites.kuaishouSite,
      name: '快手',
      currencyKey: 'local_currency_kuaishou',
      levelKey: 'local_level_kuaishou',
      accentColor: Color(0xFFFF7900),
      badge: '🎥',
    ),
  ];

  static const _platformGifts = <String, List<LocalGift>>{
    Sites.bilibiliSite: [
      LocalGift(
        id: 'bili_snack',
        nameKey: 'local_gift_bili_snack',
        emoji: '🌶️',
        price: 10,
        color: LiveMessageColor(255, 102, 102),
      ),
      LocalGift(
        id: 'bili_tv',
        nameKey: 'local_gift_bili_tv',
        emoji: '📺',
        price: 100,
        color: LiveMessageColor(84, 197, 248),
        anim: 'full',
      ),
      LocalGift(
        id: 'bili_voyage',
        nameKey: 'local_gift_bili_voyage',
        emoji: '⚓',
        price: 1980,
        color: LiveMessageColor(255, 99, 146),
        effect: 'full',
        anim: 'full',
      ),
    ],
    Sites.douyuSite: [
      LocalGift(
        id: 'douyu_ball',
        nameKey: 'local_gift_douyu_ball',
        emoji: '🐟',
        price: 10,
        color: LiveMessageColor(255, 144, 0),
      ),
      LocalGift(
        id: 'douyu_plane',
        nameKey: 'local_gift_douyu_plane',
        emoji: '✈️',
        price: 400,
        color: LiveMessageColor(84, 197, 248),
        anim: 'fly',
      ),
      LocalGift(
        id: 'douyu_rocket',
        nameKey: 'local_gift_douyu_rocket',
        emoji: '🚀',
        price: 500,
        color: LiveMessageColor(255, 123, 0),
        anim: 'launch',
      ),
      LocalGift(
        id: 'douyu_super_rocket',
        nameKey: 'local_gift_douyu_super_rocket',
        emoji: '🛰️',
        price: 2000,
        color: LiveMessageColor(255, 76, 0),
        effect: 'full',
        anim: 'full',
      ),
    ],
    Sites.huyaSite: [
      LocalGift(
        id: 'huya_stick',
        nameKey: 'local_gift_huya_stick',
        emoji: '✨',
        price: 10,
        color: LiveMessageColor(255, 202, 40),
      ),
      LocalGift(
        id: 'huya_sword',
        nameKey: 'local_gift_huya_sword',
        emoji: '⚔️',
        price: 300,
        color: LiveMessageColor(255, 174, 0),
        anim: 'fly',
      ),
      LocalGift(
        id: 'huya_one',
        nameKey: 'local_gift_huya_one',
        emoji: '🐯',
        price: 1000,
        color: LiveMessageColor(255, 128, 0),
        effect: 'full',
        anim: 'full',
      ),
      LocalGift(
        id: 'huya_treasure',
        nameKey: 'local_gift_huya_treasure',
        emoji: '🗺️',
        price: 3000,
        color: LiveMessageColor(255, 215, 64),
        effect: 'full',
        anim: 'full',
      ),
    ],
    Sites.douyinSite: [
      LocalGift(
        id: 'douyin_heart',
        nameKey: 'local_gift_douyin_heart',
        emoji: '💖',
        price: 10,
        color: LiveMessageColor(254, 44, 85),
      ),
      LocalGift(
        id: 'douyin_badge',
        nameKey: 'local_gift_douyin_badge',
        emoji: '🎖️',
        price: 200,
        color: LiveMessageColor(255, 86, 124),
        anim: 'fly',
      ),
      LocalGift(
        id: 'douyin_carnival',
        nameKey: 'local_gift_douyin_carnival',
        emoji: '🎡',
        price: 3000,
        color: LiveMessageColor(254, 44, 85),
        effect: 'full',
        anim: 'full',
      ),
    ],
    Sites.kuaishouSite: [
      LocalGift(
        id: 'kuaishou_coffee',
        nameKey: 'local_gift_kuaishou_coffee',
        emoji: '☕',
        price: 10,
        color: LiveMessageColor(255, 121, 0),
      ),
      LocalGift(
        id: 'kuaishou_crown',
        nameKey: 'local_gift_kuaishou_crown',
        emoji: '👑',
        price: 500,
        color: LiveMessageColor(255, 152, 0),
        anim: 'fly',
      ),
      LocalGift(
        id: 'kuaishou_rocket',
        nameKey: 'local_gift_kuaishou_rocket',
        emoji: '🎆',
        price: 2888,
        color: LiveMessageColor(255, 87, 34),
        effect: 'full',
        anim: 'full',
      ),
    ],
  };

  static const titles = <String>['listener', 'night_owl', 'supporter', 'guardian'];

  int get level => levelForExperience(experience.v);

  String get titleLabel => i18n('local_title_${selectedTitle.v}');

  static int levelForExperience(int value) => (value < 0 ? 0 : value) ~/ 500 + 1;

  static String normalizeUserName(String value) {
    final name = value.trim();
    if (name.isEmpty) return '';
    return name.substring(0, name.length.clamp(0, 20).toInt());
  }

  void updateName(String value) {
    final name = normalizeUserName(value);
    if (name.isNotEmpty) userName.v = name;
  }

  void recharge(int amount) {
    if (amount <= 0) return;
    coins.v += amount;
    _addHistory('${i18n('local_recharge_record')} +$amount');
  }

  static List<LocalGift> giftsForPlatform(String platform) => _platformGifts[platform] ?? gifts;

  static LocalPlatformPack packForPlatform(String platform) =>
      platformPacks.firstWhere((pack) => pack.id == platform, orElse: () => platformPacks.first);

  static String platformBadgeKey(String platform) => switch (platform) {
    Sites.bilibiliSite => 'local_badge_bilibili',
    Sites.douyuSite => 'local_badge_douyu',
    Sites.huyaSite => 'local_badge_huya',
    Sites.douyinSite => 'local_badge_douyin',
    Sites.kuaishouSite => 'local_badge_kuaishou',
    _ => 'local_badge_generic',
  };

  String profileLabel(String platform) {
    final parts = <String>[];
    if (showPlatformBadge.v) parts.add('${packForPlatform(platform).badge} ${i18n(platformBadgeKey(platform))}');
    parts.add(titleLabel);
    return parts.join(' · ');
  }

  LiveMessage createChat(String text, {String platform = ''}) {
    return LiveMessage(
      type: LiveMessageType.chat,
      userName: '${profileLabel(platform)} · ${userName.v}',
      message: text.trim(),
      color: LiveMessageColor.white,
      userLevel: showLevelBadge.v ? level.toString() : '',
      isLocal: true,
    );
  }

  LiveMessage? sendGift(LocalGift gift, {String platform = ''}) {
    if (!enabled.v) return null;
    // 金豆限制已取消（2026-09-28 用户要求）：本地礼物随便送，不再检查/扣除
    // 余额；经验与等级仍按礼物价值增长。
    experience.v += gift.price;
    final giftName = i18n(gift.nameKey);
    final badge = profileLabel(platform);
    final message = '${gift.emoji} $badge · ${userName.v} ${i18n('local_sent_gift')} $giftName ×1';
    _addHistory(message);
    return LiveMessage(
      type: LiveMessageType.gift,
      userName: userName.v,
      message: message,
      data: {
        'giftId': gift.id,
        'giftCount': 1, // 与网络礼物字段保持一致
        'giftName': giftName,
        'giftIcon': '', // 本地礼物无网络图标
        'price': gift.price,
        'local': true,
        'platform': platform,
        'effect': enableGiftEffects.v ? gift.effect : 'none',
        'anim': enableGiftEffects.v ? gift.anim : 'none',
        'emoji': gift.emoji,
      },
      color: gift.color,
      userLevel: showLevelBadge.v ? level.toString() : '',
      fansName: titleLabel,
      isLocal: true,
    );
  }

  void _addHistory(String value) {
    history.insert(0, value);
    if (history.length > 30) history.removeRange(30, history.length);
  }

  void clearHistory() => history.clear();
}
