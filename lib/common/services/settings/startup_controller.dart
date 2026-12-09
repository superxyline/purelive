import 'package:pure_live/get/get.dart';
import 'package:pure_live/core/site/huya_site.dart';

/// 启动期杂项。
///
/// 原「开机自启」开关（`enableStartUp`）对应的 `setupLaunchAtStartup()` 一直是
/// 空实现、从未生效，2026-12-07 连同设置入口一并移除。这里只保留虎牙 UA 预热，
/// 以及空的备份序列化壳——`startup` 段仍要存在于备份 JSON 里，老备份才能导入。
class StartupController extends GetxController {
  @override
  void onInit() {
    super.onInit();
    loadHuyaUa();
  }

  Future<void> loadHuyaUa() async {
    HuyaSite().getHuYaUA();
  }

  Map<String, dynamic> toJson() {
    return {};
  }

  void fromJson(Map<String, dynamic> json) {}

  static Map<String, dynamic> extractConfig(Map<String, dynamic>? rootConfig) {
    return {};
  }

  static Map<String, dynamic> mergeConfig(Map<String, dynamic> rootConfig, Map<String, dynamic> updateFields) {
    final startup = Map<String, dynamic>.from(rootConfig['startup'] ?? {});
    updateFields.forEach((k, v) => startup[k] = v);
    rootConfig['startup'] = startup;
    return rootConfig;
  }
}
