# 涟漪 Ripple

**朋友晚到 40 分钟，还赶得上 17:00 的返程车吗？** 照原计划走，会晚 10 分钟。涟漪会算出哪一段耽误了时间，帮你比较「一起看下一场」和「先入场，看完再会合」两种选择。

涟漪是一款用 Flutter 开发的日程助手。Android 版支持手动录入、分享文本、图片识别和系统通知。Web 版可以编辑日程、查看行程关系、体验冲突分析和方案确认。

## 快速体验 · 小明晚到 40 分钟

在「日程」页选择一个空白日期，点「创建看展示例」。原计划是 14:00 与小明集合、14:30 入场、17:00 乘车返程。下面两种方式任选一种，都无需模型密钥或通知权限。

- **直接模拟（Android 和 Web）**　点「模拟朋友晚到 40 分钟」，示例中的集合时间会改为 14:40。点「查看冲突」对比方案。
- **用文本触发（Android）**　如果示例建在今天，点「＋ → 录入事件」，粘贴 `小明今天下午晚到40分钟`，点「从原文填入下方字段」，再点「保存事件」。在详情里查看「与朋友集合」的关联依据和「事件影响预览」，再点「对比重规划方案」。预览时原日程保持不变。

从集合地点到美术馆需要 10 分钟，最早 **14:50** 入场。按原计划参观两小时，再走 20 分钟，最早 **17:10** 到车站，比发车时间晚 10 分钟。

| 可选方案 | 看展与会合 | 返程 |
| --- | --- | --- |
| 改到 15:00 入场 | 和小明一起看展，参观 90 分钟 | 17:00 |
| 按原时间入场，看完展再会合 | 14:30 先入场，16:30 在美术馆出口会合 | 17:00 |

选中方案，点「确认并更新行程」，回到时间轴核对结果。15:00 场次来自演示数据，确认操作只更新本机日程。

## 把消息变成日程

| Android 入口 | 需要的配置 | 何时写入日程 |
| --- | --- | --- |
| 「＋ → 手动添加」 | 无 | 填好行程，点「保存行程」 |
| 「＋ → 录入事件」或从其他应用分享纯文本 | 无，本机按规则解析单条事件 | 「保存事件」先存入收件箱。新增安排需点「加入行程」并保存 |
| 「＋ → 图片识别日程」或分享图片 | AI 模型 | 勾选识别结果，点「加入日程」。缺少具体时间的安排需手动添加 |
| 「设置 → 允许读取通知的应用」 | 系统通知读取权限、应用选择和 AI 模型 | 时间明确且有效的新增安排会自动加入。变更、延误和取消先显示影响，已有日程由你决定如何调整 |

### 核对事件与原文

在「设置 → 查看最近通知」里可以找到手动输入、分享文本和系统通知。打开详情，点「核对事件」修改名称、类型、原时间和新时间、地点、参与人、重要程度或有效状态。

例如，录入 `明天下午的会议提前到上午十点。` 时，涟漪会填入明天 10:00。原文只说了“下午”，所以原时刻留空。你可以补上原时刻，帮助涟漪区分同名会议。

- **待确认**　新增通知缺少具体时间、含有“可能”“也许”等措辞，或模型给出的提取置信度低于 70% 时，先留在收件箱。模型未返回分数时，涟漪会显示「未提供置信度」，并按时间和措辞判断。
- **已失效**　停止提供该事件的关联与导入操作。更正事件或标为失效都不会改写已经保存的行程。
- **查看事件来源**　打开从事件加入的行程，点右上角的来源图标，可在收件箱保留期内回看原文、来源和接收时间。

### 处理已有行程的变动

编辑行程时，可以设置「可调整」「预约时段」或「固定时间」，选择高、普通、低三级优先级，并指定前置行程和转场时间。在「关系」页可以检查这些依赖。

1. **找到原行程。** 涟漪根据原日期、时段、活动名称、参与人和地点等信息匹配。候选接近时，点「选择关联行程」手动指定。
2. **查看后续影响。** 「事件影响预览」列出原定时间和预计最早时间。两项安排之间的空档足够时，延误会在这里被吸收。取消事件会列出需要核对的后续安排。
3. **决定如何调整。** 同一天内，时间明确、地点不变的可调整行程可以进入「对比重规划方案」。涟漪保留固定时间，优先减少对高优先级行程的改动。跨日、换地点或找不到可行方案时，请打开原行程核对。

## 配置 Android 通知与图片识别

1. 在「设置 → AI 模型设置」填写模型服务地址、模型名称和 API 密钥，点「保存模型配置」。应用预填 `https://api.deepseek.com` 和 `deepseek-flash`，也可以使用支持 Chat Completions JSON 输出的 HTTPS 服务。
2. 如果要读取系统通知，进入「设置 → 允许读取通知的应用」，授予系统权限，打开「允许读取应用通知」，再勾选应用。只用图片识别时可以跳过这一步。
3. 在「设置 → 查看最近通知」检查提取结果。通知里的“今天”和“明天”按接收时的本地日期解释。再次打开涟漪时，可逐项决定是否保留自动加入的安排。重复通知与已编辑的时间冲突时，可保持现状、改回通知时间或另加一项。

<details>
<summary>数据保存与模型请求</summary>

- 日程按日期保存在本机。旧版未分日期的行程在首次升级时归入当天，缺少优先级的行程默认为普通。
- 手动输入和分享文本存放在一起，系统通知单独保存。每类最多保留 50 条，保留期为 7 天。应用更新同一条通知时，旧原文可能被替换。关闭系统通知读取权限后，涟漪会在下次读取时清除系统通知记录。
- 自动解析会把所选应用的通知来源、标题、正文和接收时间发给配置的模型服务。检测到常见验证码提示的通知只在本机保存。API 密钥使用 Android Keystore 加密后存储。
- 图片使用随 APK 打包的 ML Kit 中文 OCR 模型在本机识别。涟漪将识别出的文字和当前本地时间发给模型，原图留在本机。
- 「设置 → 开发 → 日志」最多保留 100 条本机记录，可能包含原文、提示词和模型回复。分享日志前请检查敏感内容，可用「清空日志」删除记录。

</details>

<details>
<summary>收不到通知或模型没有返回结果</summary>

- 如果安装 APK 后系统提示「受限制的设置」，可在涟漪的应用信息页右上角菜单选择「允许受限制的设置」，再返回通知读取设置。参见 [Android 帮助](https://support.google.com/android/answer/12623953?hl=zh-Han)。
- 检查通知总开关、所选应用和模型配置。若详情中有「手动整理事件」，可以直接根据原文填表。
- 检查「设置 → 开发 → 阻断 API 发送」。开启时，通知和图片解析只生成本地请求日志，尚未发送的排队请求也会被拦下。关闭后新请求恢复发送，已拦下的历史通知不会自动补发。

</details>

## 本地开发

项目使用 Flutter 3.50.1、Dart 3.14。构建 Android 版还需 JDK 17 和 Android SDK 36。在仓库根目录执行以下命令。

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

安装包位于 `build/app/outputs/flutter-apk/app-release.apk`。当前 [Android 构建配置](android/app/build.gradle.kts) 使用调试密钥签名，正式分发前请配置发布签名。

### Web 预览

```bash
flutter build web --no-web-resources-cdn
python -m http.server 8781 --bind 127.0.0.1 --directory build/web
```

打开 [本机预览](http://127.0.0.1:8781/)。Web 版的加号直接打开行程编辑器。

<details>
<summary>Android 构建与 OCR 排错</summary>

- Windows 上遇到路径兼容问题时，可用临时盘符映射工作区，并使用纯英文的工程与 SDK 路径。
- 首次构建需要下载 `com.google.mlkit:text-recognition-chinese:16.0.1`。若 Google Maven 访问较慢，可在 [Gradle 仓库配置](android/build.gradle.kts) 的 `allprojects.repositories` 中把 `maven("https://maven.aliyun.com/repository/google")` 放在 `google()` 前面。
- Release 版曾因 R8 移除 ML Kit 反射调用的无参构造函数而出现 `SharedPrefManager` 空引用。请保留 [R8 规则](android/app/proguard-rules.pro)。[PR #6 的验证记录](https://github.com/SWCONTEST12306/ripple-flutter/pull/6) 覆盖 Android 13 模拟器上的分享图片、系统选图和重启后读取。OCR 在本机运行，结构化结果由模拟模型服务返回。

</details>

### 代码入口

| 想了解的行为 | 从这里开始 |
| --- | --- |
| 文本如何填入事件字段 | [本地解析](lib/features/notifications/event_text.dart) · [事件编辑](lib/features/notifications/event_editor.dart) · [有效状态](lib/features/notifications/notification_analysis.dart) |
| 哪些通知会写入日程 | [自动导入与去重](lib/features/notifications/notification_import.dart) · [收件箱与核对](lib/features/notifications/notification_inbox_page.dart) |
| 如何找到原行程并计算影响 | [行程匹配](lib/features/notifications/schedule_matcher.dart) · [关联记录](lib/features/notifications/notification_association.dart) · [影响预览](lib/features/notifications/notification_impact.dart) |
| 如何生成并应用方案 | [依赖与规划算法](lib/features/itinerary/itinerary.dart) · [确认页](lib/features/itinerary/review_page.dart) · [日程存储](lib/features/itinerary/plan_controller.dart) |
| Android 如何接收消息和图片 | [原生层](android/app/src/main/kotlin/com/ripple/itinerary/) · [图片识别与导入](lib/features/image_schedule/) |
| 如何验证改动 | [事件回归测试](test/notification_flow_test.dart) · [行程算法测试](test/itinerary_test.dart) · [核心交互测试](test/core_flow_test.dart) |

界面使用 [Material UI](https://pub.dev/packages/material_ui) 和 [dynamic_color](https://pub.dev/packages/dynamic_color)，状态由 [Riverpod](https://pub.dev/packages/flutter_riverpod) 管理，日程通过 [shared_preferences](https://pub.dev/packages/shared_preferences) 保存。Android 使用系统字体，Web 附带 Noto Sans SC 中文补字。[字体许可证](assets/OFL.txt)
