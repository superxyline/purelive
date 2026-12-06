<p align="center">
  <img src="assets/icons/icon.png" alt="专注直播" width="150">
</p>

<p align="center">
  <b>专注直播 · Focus Live</b><br>
  <sub>原「纯粹直播（纯净版）」，仅更名：包名与本地数据不变，可直接覆盖升级</sub>
</p>

<p align="center">
  <b>五平台直播聚合，一套 APK 三端自适应。</b><br>
  手机竖屏、平板侧栏、电视遥控器 UI 自动切换；手机、平板、电视之间一键互传关注与登录态；
  再配一套 NAS / 云服务器上的 Web 服务端，浏览器里也有完整的观看体验。
</p>

<p align="center">
  <a href="https://github.com/superxyline/purelive/releases/latest"><b>下载安装</b></a> ·
  <a href="#快速开始"><b>快速开始</b></a> ·
  <a href="#功能列表"><b>功能列表</b></a> ·
  <a href="#服务端部署-nas--云服务器--windows-电脑"><b>服务端部署</b></a> ·
  <a href="#常见问题"><b>常见问题</b></a> ·
  <a href="https://github.com/liuchuancong/pure_live"><b>上游仓库</b></a> ·
  <a href="https://gitee.com/superxyline/purelive">Gitee 镜像</a>
</p>

<p align="center">
  <a href="https://github.com/superxyline/purelive/releases/latest"><img src="https://img.shields.io/github/v/release/superxyline/purelive?color=7F77DD&label=%E6%AD%A3%E5%BC%8F%E7%89%88" alt="Latest release"></a>
  <a href="https://github.com/superxyline/purelive/releases"><img src="https://img.shields.io/badge/Android-7.0%2B-3DDC84" alt="Android 7.0+"></a>
  <img src="https://img.shields.io/badge/CPU-arm64%20%7C%20v7a%20%7C%20x86__64-3C3489" alt="arm64 | v7a | x86_64">
  <img src="https://img.shields.io/badge/%E7%9B%B4%E6%92%AD%E5%B9%B3%E5%8F%B0-5-534AB7" alt="5 platforms">
  <img src="https://img.shields.io/badge/license-AGPL--3.0-6A62C9" alt="AGPL-3.0 license">
  <a href="https://github.com/superxyline/purelive/stargazers"><img src="https://img.shields.io/github/stars/superxyline/purelive?style=flat&color=EA4AAA" alt="Stars"></a>
</p>

<table>
  <tr>
    <td width="33%" valign="top">
      <b>一套 APK，三端自适应</b><br>
      启动自动检测设备形态：电视进大屏遥控器 UI、平板进侧边栏布局、手机进竖屏触屏界面，无需手动配置。
    </td>
    <td width="33%" valign="top">
      <b>三端互推，免扫码</b><br>
      手机 / 平板 / 电视自动发现同一 Wi-Fi 下的专注直播设备，一键互传关注与登录态；接收端确认后按并集合并，已有的不重复。
    </td>
    <td width="33%" valign="top">
      <b>液态玻璃导航</b><br>
      自写 fragment shader 的浮动玻璃胶囊导航：边缘折射、弹簧水滴选中、按住变放大镜、底栏拖拽换页。
    </td>
  </tr>
</table>

<p align="center">
  <a href="preview_image/phone.png"><img src="preview_image/phone.png" width="280" alt="手机 · 竖屏关注页"></a>
  <a href="preview_image/pad.png"><img src="preview_image/pad.png" width="600" alt="平板 · 横屏侧边栏"></a>
  <a href="preview_image/tv.png"><img src="preview_image/tv.png" width="600" alt="电视 · 遥控器 UI"></a>
</p>

<p align="center">
  <sub>左：手机竖屏关注页（液态玻璃底栏） · 中：平板横屏侧边栏 · 右：电视遥控器 UI</sub>
</p>

## 与原版相比的核心变化

| 项目 | 原版 pure_live | 专注直播 / Focus Live（自用修改版） |
| --- | --- | --- |
| 应用名称 | Pure Live | 专注直播（中文）/ Focus Live（英文），包名与数据不变，可直接覆盖升级 |
| 目标平台 | Android / Windows / Linux / macOS / iOS | 仅 Android（arm / arm64 / x86_64，三端界面自适应） |
| 直播平台 | 30+ 平台 | 聚焦哔哩哔哩 / 斗鱼 / 虎牙 / 抖音 / 快手 |
| 电视端 | 无 | 大屏遥控器 UI + 弹幕飘屏 + 扫码/互推同步 |
| 跨端同步 | 无 | WebDAV + 扫码一键同步 + NAS 常连同步 + **三端局域网互推** |
| 赛事中心 | 无 | CS / LOL / VALORANT / DOTA2 赛程赛果与关注 |
| 醒目留言 | 无 | B站 SC 卡片 + 全屏弹窗 + 虎牙醒目留言 |
| 真实发弹幕 | 仅本地回显 | B站登录后真实发送 |
| 双开 / 副音轨 | 无 | 双窗口对比观看；副音轨听解说 + 画面指纹自动对齐 |
| 本地互动 | 无 | 本地资料、礼物、等级经验（金豆无限制） |
| 本地数据加密 | 明文 | AES + 系统密钥加密 |
| 液态玻璃导航 | 无 | 浮动玻璃胶囊 + 弹簧水滴 + 折射 shader |
| 播放稳定性 | 基础 | 斗鱼 5 分钟踢线无缝续流、断流 EOS 秒级自愈、播放中停摆自愈、B站三层取流兜底 |
| 老设备渲染兼容 | 默认 Impeller | 关闭 Impeller、回退 Skia 渲染，Tegra 电视不再黑屏 |

## 快速开始

### 前置条件

- Android 7.0+ 设备（手机 / 平板 / 安卓电视盒子均可）；
- CPU：`arm64-v8a`（手机 / 平板）/ `armeabi-v7a`（电视）/ `x86_64`（模拟器）；
- 想在浏览器里看直播：任意能跑 Docker 的 NAS / 云服务器 / Windows 电脑（见[服务端部署](#服务端部署-nas--云服务器--windows-电脑)，可选）。

### 安装

从 [GitHub Releases](https://github.com/superxyline/purelive/releases/latest)（国内可用 [Gitee Releases](https://gitee.com/superxyline/purelive/releases)）按设备下载对应包：

| 安装包 | 适合设备 |
| --- | --- |
| `PureLive-v<版本>-arm64-v8a.apk` | 手机 / 平板（主流 64 位设备） |
| `PureLive-v<版本>-armeabi-v7a.apk` | 安卓电视 / 老设备（32 位） |
| `PureLive-v<版本>-x86_64.apk` | 模拟器 |

直接安装覆盖升级，数据（关注 / 登录态 / 设置）全部保留。各版本更新内容见 [RELEASE_NOTES.md](RELEASE_NOTES.md)。

> 64 位电视 / 盒子（如 NVIDIA Shield TV）优先装 `arm64-v8a`；老设备或 32 位系统再用 `armeabi-v7a`。

- 首次使用：首页页签选平台 → 「账号」登录对应平台（B站 / 斗鱼 / 虎牙 / 抖音 / 快手网页登录），未登录也能看大部分直播；
- **电视 / 盒子**：启动即大屏遥控器 UI，配合「扫码同步」或「局域网互推」把手机的关注与登录态传过去；
- NAS / 云服务器 / Windows 便携版的 Web 服务端部署见[下文](#服务端部署-nas--云服务器--windows-电脑)。

### 自编译

```bash
git clone https://gitee.com/superxyline/purelive.git && cd purelive
flutter pub get
flutter analyze --no-pub                                  # 构建门禁：lib/ 零 error
flutter build apk --release --target-platform android-arm64
```

| 依赖 | 版本要求 | 说明 |
| --- | --- | --- |
| Flutter SDK | 3.x（实测 3.47.0） | [flutter.dev](https://flutter.dev) 或国内镜像 |
| Android SDK | cmdline-tools + API 34+ | Android Studio 或 `sdkmanager` |
| JDK | 17+ | AGP 要求 |

- 产物在 `build/app/outputs/flutter-apk/`；单架构构建产物为 `app-release.apk`，多架构带 ABI 后缀；
- 电视（32 位）构建：`flutter build apk --release --target-platform android-arm -PtargetAbi=armeabi-v7a`；
- Gradle 下载慢：仓库提供 `tool/gradle-cn-mirrors.init.gradle` 国内镜像脚本，配合 `--init-script` 使用；
- 改动 `lib/` 后提交前请重跑 analyze + 构建双验证，避免启动崩溃类回归。

## 功能列表

本仓库是 [pure_live](https://github.com/liuchuancong/pure_live)（AGPL-3.0）的个人自用修改版，专注 Android 三端。以下按模块列出二开新增与增强（括号内为引入版本）。

### 多端适配与导航

- **电视模式**【v2.6.0】：电视 / 盒子启动即大屏遥控器 UI（大字号焦点高亮 + 索引导航、完整遥控键位、自研弹幕飘屏、播放兼容模式开关），手机 / 平板界面零改动；
- TV 体验修复与增强【v2.6.2】：返回键须 2 秒内连按两次才退出桌面（防误退）、设置页焦点自动滚动（全部设置项可达）、菜单键一键刷新关注开播状态/热门列表/搜索结果；
- **电视兼容修复**【v2.6.5】：修复按遥控返回后界面变成竖屏手机分辨率且无法恢复（1080p 电视逻辑最短边 540dp，被 600dp 的平板阈值误判成手机）；Shield TV 等 Tegra 设备在 Impeller 下黑屏 → 关闭 Impeller、全端回退 Skia 渲染保证可播；
- **TV 焦点与关注页重构**【v2.6.6】：关注页三态页签（已开播 / 未开播 / 全部，与手机一致）；侧栏 OK 只切换不跳焦点、页签行与网格分级导航、分类页平台行纳入遥控焦点；关注页刷新升级为拉详情（标题 / 封面 / 热度 / 开播状态一起更新），刷新结果与手机端一致；
- **TV 长按卡片菜单**【v2.6.6】：长按 OK 弹「开播即置顶 / 移出关注」菜单（置顶上限 3 个，手机端同样受限）；卡片左上角「📌置顶」角标；
- **TV 开播默认清晰度**【v2.7.0】：设置 → 播放器新增「开播默认清晰度」，进直播间自动选档；遥控 `←/→` 直接换档、OK 循环；与手机端「首选清晰度」共用配置，同时写入移动网络档位（电视接 4G 路由/热点也生效）；
- **TV 返回防抖**【v2.6.6】：修复部分遥控器一次按压双发返回事件导致「呼出控制栏后按一次返回直接退到关注列表」，返回 / 菜单键均 250ms 防抖；
- **液态玻璃导航**【v2.6.1】：手机底部导航与平板侧栏切换为浮动玻璃胶囊——fragment shader 边缘折射（厚透镜）、弹簧水滴选中（拉伸变形 / 按住放大镜）、手机底栏按住拖拽滑动换页（橡皮筋阻尼 + 触觉反馈）；shader 不可用时三级降级（磨砂 → 纯色）；
- 横竖屏适配【v2.2.0】：平板恒横屏，手机全屏 / 竖屏智能切换（可跟随直播源）；
- 全屏几何过渡【v2.4.0】：全屏 / 非全屏互切时画面按流真实比例几何放大缩回，多次连续切换不累积偏移；
- 背景与壁纸：纯色 / 渐变 / 本地图片 / 在线壁纸 / 本地与网络视频动态壁纸，暗化遮罩与高斯模糊可调，直播播放期间自动让出解码器；
- 导航自定义：底部页签排序显隐自由配置；页签双击刷新；
- 重力感应自动全屏：横屏直播间横持转竖持自动退出全屏，可关。

### 直播观看

- 五平台聚合：哔哩哔哩 / 斗鱼 / 虎牙 / 抖音 / 快手，页签选中色跟随平台品牌色；
- 取流画质对齐【v2.2.1】：各平台取流参数、签名与 UA 对齐官方网页（B站 WBI 签名 / 斗鱼 ub98484234 / 抖音 a-bogus / 虎牙 anticode），按服务端实际档位选线路；
- B站取流三层兜底【v2.3.1】：WBI 签名 → 免签名参数 → 服务端最高档，不再「首页能刷、点进去全部读取失败」；
- 斗鱼原画无缝续流【v2.3.0】：本地 FLV 中继在 5 分钟踢线到期前预签接流，播放器看到一条连续流；
- **斗鱼游客兜底**【v2.7.0】：账号 cookie 不可用（登录态失效 / 令牌被吊销 / 被风控）时自动丢弃账号字段、换新设备号重新取流——登录仍是原画，未登录或登录失效也能看（档位按服务端允许）；接口偶尔不给 CDN 列表时回退服务端默认线路；
- 断流 EOS 秒级自愈：CDN 断流 0.25 秒自动换流、停摆 8 秒换线、卡缓冲 12 秒换线、连换 4 次才报错；连接 4 分钟后主动预签下一批地址；
- 播放容错：HEVC 无画面线路自动后置、7 秒无画面自动换线；登录态降档提醒；
- Anime4K 超分、直播缓冲调节、loudnorm 音量均衡、双指缩放画面、一键临时静音、画面遮挡块（模糊框遮广告）、直播间信息 OSD、CDN 测速排序；
- **音量增强（最高 200%）**【v2.7.0】：设置 → 视频 → 音频设置可开启，音量上限从 100% 放宽到 200%；超出部分走内核准入限幅（alimiter）不破音，移动端系统音量仍封顶 100%、超出由内核增益叠加；音量条 100%–200% 段显示橙色，手势 / 悬浮音量条 / 键盘 ↑↓ / 副音轨音量同步支持；
- 虎牙未登录回退：风控「未开播」场景自动以隐藏 WebView 取回真实开播状态。
- **斗鱼登录态自动续期**【v2.6.3】：扫码登录即捕获 passport 域 LTP0 续期密钥，7 天会话到期前自动续期滚动，不再需要手动重扫；账号页显示「自动续期 至 …」状态；
- **账号昵称显示**【v2.6.3】：账号页第三方认证的虎牙/快手显示用户名而非 UID（虎牙 getUserProfile 接口、快手登录页提取），空时回退 UID。
- **抖音游客凭证改走注册接口**：游客 ttwid 由字节注册接口获取（缓存 6 小时，失败回退首页 Set-Cookie），接口报错自动换新凭证重试一次；退出登录后不再沿用旧登录态。
- **抖音游客 720p 网页线路兜底**：未登录且最高档起播后实际解码只有 720p 时，自动追加「网页线路」切过去；分辨率没提高或 20 秒内未起播自动切回原线路（每个房间每次使用最多尝试一次）。

### 弹幕系统

- 弹幕深度定制：模板、位置、样式、速度、描边、透明度、字体、互动手势；礼物卡片 8 方位；
- 弹幕大帧解码移出 UI 线程【v2.6.1】：B站 / 斗鱼 / 抖音解压与协议解析进独立 isolate（串行队列保序 + 16 MiB 积压熔断 + 失败回退同步），高峰期不再挤占界面线程；
- TV 弹幕飘屏重写【v2.6.2】：铺满整屏动态车道 + 防重叠选道 + TextPainter 精确测宽，不再集中上半屏、不叠字；
- 弹幕回看：上滑看历史弹幕，10 秒无操作自动回底；程序滚动不误判为用户操作；
- 弹幕屏蔽：普通词 / 正则 / 通配符 / 智能分词选择 / 屏蔽用户；重复与相似弹幕合并过滤；
- **B 站官方屏蔽**【v2.6.5】：设置 → 互动体验 →「官方屏蔽」一键拉取 B 站账号云端的屏蔽关键词与屏蔽用户，本地存快照、离线可用；「管理列表」增删关键词直传云端（未登录时仅本地生效）；官方关键词 5 平台全局生效，屏蔽用户仅 B 站直播间生效；
- **房间级屏蔽**【v2.6.5】：直播间内「关键词屏蔽」添加的词只对当前直播间生效（按平台 + 房间号单独存）；长按词条可「升入官方屏蔽」全局生效，已登录 B 站时自动同步云端；
- 醒目留言（SC）：B站 SC 卡片 + 全屏弹窗；虎牙醒目留言（WUP 拉取 + WS 通知，补偿窗口去重）；总开关在「互动体验」设置页；
- 礼物卡片：弹幕列表卡片展示 + 全屏左下角实时堆叠（3 秒合并、按价格分档时长）；虎牙礼物目录增强、B站 SEND_GIFT_V2、抖音钻石单价；
- 弹幕 WS 走应用代理【v2.2.0】，配代理场景弹幕不再直连；
- **弹幕省电**【v2.6.6】：App 退后台（未开画中画）自动断开弹幕 WebSocket（心跳 / 收流 / 解码全停），回前台自动重连；无活动弹幕时暂停弹幕渲染循环（Flame 引擎空闲自停 + TV 飘屏空闲停 tick），隐藏弹幕时同步 mute 渲染 ticker。

### 关注与互推

- 关注三态页签：已开播 / 未开播 / 已关注，纯净卡片展示；开播时长角标可开关；
- **观看历史页签**【v2.6.3】：关注页第 4 个页签「历史记录」，最近观看的直播间倒序展示、点击直达；上限五档可选（10/20/30/50/100，默认 20，设置 → 通用），支持一键清空；
- **列表交互统一**【v2.6.4】：平板/桌面与手机同为「无限往下追加」（热门/分区房间/分区列表/关注页），不再切片翻页换一批，翻到底提示「没有更多了」；根治平板上拉 footer 卡死（"正在刷新"一直转）；
- **双击标题 / 页签回顶部**：各页面双击顶部标题行或页签，当前主列表回到顶部（只旁听触摸，不改变原有点击 / 长按 / 横滑）；
- **斗鱼过滤轮播**：长按斗鱼页签（热门 / 分区），或在「分页设置 → 斗鱼」里开关，隐藏斗鱼热门与分区列表中的轮播、回放直播间；过滤后自动向后多取补齐每页，不会提前出现「没有更多」。
- **全屏控制栏隐藏修复**【v2.6.4】：平板全屏时左上角返回按钮/底部控制栏不再露出残留；
- **TV 返回键修复**【v2.6.4】：TV 各页面 Focus 分级返回恢复生效（搜索页收键盘等），播放页退出动画期间不再连退两级；
- **开播即置顶**【v2.6.3】：长按已关注房间 → 图钉置顶，置顶直播间开播后在已开播/已关注页签恒排最前，红色角标带「📌已置顶」标记；置顶状态随备份/NAS 同步迁移；
- 开播状态快通道：冷启动先渲染缓存，12 路并发池流式查开播状态，开播房间尽快顶上来；
- **局域网设备互推**【v2.6.1】：手机 / 平板 / 电视一键互传关注与登录态（见上）；【v2.6.2】改为按需启动——仅打开互推界面时进行发现与接收，关闭即停，待机零后台流量（两端都需停留在互推界面才能互相发现）；【v2.6.3】接收端导入登录态后广播变更，NAS 常连同步及时感知；
- 备份与传输：WebDAV 云备份、局域网扫码一键同步（关注 / 登录 / 全部设置）、NAS 服务器常连同步（关注并集双向 + 登录态托管）；
- 直播间备注与批量管理【v2.6.1】：长按编辑备注（卡片斜体强调色显示）；批量多选后一键打标签 / 备注 / 移出；【v2.6.5】修复进直播间详情刷新冲掉备注、退出后显示平台原名的问题（替换收藏条目时回填备注与标签）；
- 分区自动标签：按直播间分区自动生成标签，跨平台同分区归为一类；
- 关注复合身份【v2.2.0】：`平台:房间号` 复合判重，不同平台相同房间号不再互相覆盖。

### 互动与数据

- 本地互动：本地用户资料、平台礼物、等级与经验体系，**金豆无限制**（本地礼物随便送）；
- 真实发送弹幕：B站登录后真实发送；
- 双开观看：副窗口同看两场直播，小窗可拖动 / 互换；PiP 小窗：全屏右上角一键收进小窗（控制栏先淡出、画面再平滑滑入），小窗内继续看弹幕；
- 副音轨：看一个直播间的画面、听另一个的解说，双画面比对对齐；【v2.6.6】新增「自动对齐」——抓取主副两路画面帧做分块 DCT 指纹匹配、估算延迟差并自动暂停快的一路（静止画面 / 视角不同 / 相差超范围会拒绝并说明原因；实验性功能，欢迎反馈测试结果）；
- 观看统计：按直播间累计观看时长与礼物，价值按公开充值口径估算；
- 本地数据加密：设置与关注数据 AES + 系统密钥加密；
- ASMR / 助眠模式：新房间自动纯音频、媒体保活、定时停止；
- 赛事中心：CS / LOL / VALORANT 赛程赛果、关注比赛、官方联赛图标、热度排序与秒开；【v2.6.6】新增 Dota2（超凡电竞公开数据源，一整场 BO 为一条，含开播提醒与官方图标）。

### 搜索与跨设备

- 搜索三级回退：抖音匿名 live 搜索 → 流式搜索 → 分区检索；快手主播搜索可搜未开播；NAS 端同步移植；
- 抖音搜索翻页：下一页改用服务端游标（cursor + search_id）续接，不再按页长线性推算，翻页不漏项、不重复；接口未返回游标时自动退回原算法。
- **抖音搜索签名与兜底**【v2.7.0】：内置纯 Dart 的 `a_bogus` 签名（bdms.js / SM3 移植，Apache-2.0），补齐浏览器指纹参数、配套 UA 与 msToken 并向服务端回收 `x-ms-token`；接口要求登录（2483）或被风控校验（verify_check）时明确提示，并提供「用网页搜索抖音」一键走网页版搜索、识别到直播间回跳 App 播放。
- **搜索框粘贴分享链接直达**【v2.6.1】：五平台分享链接（含 b23.tv / v.douyin.com / v.kuaishou.com 短链）直接跳转直播间；
- **应用内网页搜索**【v2.6.1】：网页搜索改应用内 WebView，页面导航到直播间链接时一键回跳应用内播放；
- **TV 搜索扫码输入**【v2.6.1】：电视显示二维码、手机扫码输入关键词、电视自动搜索；
- 桌面快捷方式：观看时长 Top3 主播 + 赛事中心，冷启动直达。

### 省电优化【v2.6.6】

针对"耗电比原版大"反馈的系统排查，后台 / 空闲场景不再空耗电：

- 桌面小组件：未添加小组件时零网络轮询，退后台暂停定时刷新，间隔放宽至 15 分钟；
- Wi-Fi 组播锁：从进程级常驻改为仅在互推界面运行期间持有，互推关闭后 Wi-Fi 可正常休眠；
- 副音轨弹幕：显示关闭 5 分钟后自动断开第二路弹幕连接，重开零延迟重连；
- TV 播放页锁定约 60Hz（120Hz 盒子不再白耗电），退出恢复系统刷新率；
- 弹幕链路省电见[弹幕系统](#弹幕系统)。

## 服务端部署（NAS / 云服务器 / Windows 电脑）

除安卓客户端外，本项目内置**纯 Web 版**（Vue3 + Naive UI + Node 聚合后端）：五平台观看、弹幕、分区浏览、全平台搜索、B站扫码登录与发弹幕。平台 API 聚合与取流签名全部在服务端执行，浏览器无 CORS / 风控问题。三种部署形态任选：

| 形态 | 适合谁 | 部署方式 | 访问令牌 |
| --- | --- | --- | --- |
| **NAS（飞牛 fpk）** | 飞牛 OS 用户 | 应用中心手动安装 `nas/fnos/purelive.fpk` | 局域网可不设 |
| **NAS（其他）** | 群晖 / unRAID 等 | Docker Compose（`nas/deploy/`） | 局域网可不设 |
| **云服务器** | 公网随时随地 | Docker Compose 或 systemd（[nas/DEPLOY_CLOUD.md](nas/DEPLOY_CLOUD.md)） | **必设** `PURE_LIVE_TOKEN` + 建议 HTTPS |
| **Windows 电脑** | 没 NAS、临时本机用 | 绿色便携包（`nas/portable_build.sh`） | 可不设（本机） |

### Docker Compose 一条命令

```bash
git clone https://gitee.com/superxyline/purelive.git && cd purelive/nas/deploy
cp .env.example .env                 # 可选：改端口 / 令牌 / 镜像源
docker compose up -d --build         # 用户不在 docker 组时加 sudo
```

浏览器打开 `http://<NAS-IP>:8090`。一个容器搞定 WebUI + API（Node/Fastify 托管静态资源 + `/api/*`，SPA 回退）。

| 配置项（`.env`） | 说明 |
| --- | --- |
| `PORT` | 宿主机端口，默认 8090 |
| `PURE_LIVE_TOKEN` | 公网部署**必设**，之后 `/api/*` 需带令牌（WebUI 弹窗录入） |
| `NAS_MASTER_KEY` | 托管 cookie 的加密主密钥，留空自动生成到 `data/.masterkey` |
| `NODE_IMAGE` / `NPM_REGISTRY` | 构建基础镜像 / npm 源（默认国内镜像） |
| `PURE_LIVE_COOKIE_<平台>` | 可选：环境变量直接注入平台 Cookie |

**数据与备份**：全部落在 `nas/deploy/data/`（`cookies.enc`、`.masterkey`、`synced-follows.json`），迁移机器**必须连 `.masterkey` 一起带走**。**更新**：`git pull && docker compose up -d --build`。

- 弹幕 WebSocket 代理（B站 brotli、斗鱼 STT、虎牙 Tars、抖音 protobuf、快手轮询 → 统一 JSON）；
- 弹幕体验：上滑回看不 interrupted（未读计数 + 一键回底）、屏蔽面板、飘屏弹幕 + 左下角礼物卡片、7 秒无画面换线、CDN 测速、HEVC 开关；
- 关注列表服务端持久化 + 每分钟开播轮询，关注与安卓 App 经 NAS 双向同步；
- cookie 托管（AES-256-GCM 加密落盘）+ 流媒体 Referer 回退代理。

### 飞牛 OS 原生应用（fpk）

飞牛用户免 Docker：应用中心手动安装 `nas/fnos/purelive.fpk`（包内自带 Node 运行时），桌面点开即 Web 端，功能与 Docker 版一致；数据落在应用数据目录，卸载保留。

### Windows 便携版

解压便携包 → 双击 `启动.bat` → 浏览器打开 `http://localhost:8090`，与 NAS Web 端完全一致；手机 App 的「NAS 服务器同步」填电脑局域网 IP 即可双向同步关注。

## 常见问题

- **电视看斗鱼提示「读取视频信息失败」**：斗鱼取流需要登录态，电视上无法直接扫码登录斗鱼。请先在**手机 App 内登录斗鱼**（账号 → 斗鱼网页登录），再用「局域网设备互推」或「扫码同步」把登录态推给电视，电视端即可正常观看斗鱼；
- **电视怎么同步关注**：电视与手机连同一 Wi-Fi，手机「备份与恢复 → 局域网设备互推」点电视即可（或电视「扫码同步」扫手机的码）。注意部分 ROM（如澎湃 OS）的局域网权限只放行部分方向——推荐**手机 / 平板推送到电视**；
- **互推列表刷不出来**：确认两台设备都打开了专注直播且连同一 Wi-Fi；Android 16+ 未授予局域网权限时系统会静默丢弃局域网连接（对话框内会提示并跳应用详情授权）；
- **电视装不上 APK**：电视多为 32 位，请下载 `armeabi-v7a` 包（提示 `INSTALL_FAILED_NO_MATCHING_ABIS` 即选错包）；
- **抖音搜索没结果**：抖音已对搜索接口加签名与登录校验。v2.7.0 内置 `a_bogus` 签名并区分「需要登录」与「风控校验」两种失败，提示里点「用网页搜索抖音」即可用网页版搜索同一关键词并在识别到直播间后回跳 App 播放；其他平台搜索不受影响；
- **斗鱼看一段时间画面冻住**：斗鱼 CDN 对单连接固定 5 分钟踢线，App 已内置预签与秒级换流自愈，正常情况无感。

## 免责声明

- 本项目是 [pure_live](https://github.com/liuchuancong/pure_live)（AGPL-3.0）的二次开发版，整体以 **[AGPL-3.0](LICENSE)** 开源，严格限定于**个人学习与非商业用途**；
- 本项目不托管、不分发任何受版权保护的音视频内容，直播流均来自各平台公开接口；请支持正版，遵守各平台服务条款与当地法律法规，因使用产生的任何责任自行承担；
- 依据 AGPL-3.0 第 13 条，通过网络服务（NAS / 云服务器 Web 端）使用本软件的用户同样有权获取对应源码。

## 鸣谢

- **[pure_live](https://github.com/liuchuancong/pure_live) 原项目及作者 [@liuchuancong](https://github.com/liuchuancong)**：本仓库是其二开版本，多平台直播框架、播放器与弹幕体系等所有基础能力均出自原项目，特此致谢！
- **[pure_live_TV](https://github.com/liuchuancong/pure_live_TV)**：电视模式 UI 与键位交互的对齐参考，特此致谢！
- **[wzgrx/PureLive](https://github.com/wzgrx/PureLive)**：液态玻璃导航（shader 与弹簧水滴实现参考）、弹幕大帧解码移出界面线程的思路、竖屏适配与多项功能设计的灵感来源，特此致谢！
- **[PiliPlus](https://github.com/prdxxxxxxxx/PiliPlus)**：B站取流参数与 WBI 签名对齐参考，特此致谢！
- **[media_kit](https://github.com/media-kit/media-kit)**：播放器内核（mpv）的 Flutter 封装，本项目播放体验的根基，特此致谢！
- **[Anime4K](https://github.com/bloc97/Anime4K)**：直播源画质增强 shader 的原始实现，特此致谢！
- **[hls.js](https://github.com/video-dev/hls.js) / [mpegts.js](https://github.com/xqq/mpegts.js)**：Web 服务端播放器内核（HLS / FLV 播放），特此致谢！
- **[Naive UI](https://github.com/tusen-ai/naive-ui) 与 Vue3**：Web 服务端前端界面的组件基础，特此致谢！
- **[Douyin_TikTok_Download_API](https://github.com/Evil0ctal/Douyin_TikTok_Download_API)（Apache-2.0）**：抖音搜索 `a_bogus` 签名的参考实现，本项目通过 [dart_simple_live_fork](https://github.com/sunset-L/dart_simple_live_fork) 的 Dart 移植版接入（署名与许可头保留在源码中）；
- **[DouyuUtils](https://github.com/hua0512/DouyuUtils) 与 ABogus 纯 Dart 移植**：斗鱼 / 抖音签名的纯 Dart 实现（脱离 JS 运行时），特此致谢！
- 上游致谢：[dart_simple_live](https://github.com/xiaoyaocz/dart_simple_live) 等项目与开源社区。

<p align="center">
  如果这个项目帮你把直播看得更舒坦了，一个 ⭐ 就是给维护者最好的鼓励。
</p>
