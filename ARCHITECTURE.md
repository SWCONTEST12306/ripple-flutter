# 涟漪（Ripple）项目结构与功能地图

> 面向后续接手或使用 AI 工具的开发者。本文基于对 `lib/**/*.dart`、`android/app/src/main/kotlin/**/*.kt`、`test/**`、清单与 Gradle 配置的**静态阅读**整理，未编译、未运行。
> `build/`、`.dart_tool/`、`web/`、`assets/`（仅 Web 字体）不在范围内；Android 是唯一具备「通知 → AI → 自动导入」完整链路的平台（Web 仅保留日程编辑、看展示例与方案确认）。

---

## 0. 一句话概括

**Flutter 负责界面、日程模型、通知关联规则、影响传播与重规划决策；Kotlin 负责系统通知监听、AI（Chat Completions）调用、密钥加密、通知收件箱与诊断日志。** 两边通过 4 个 MethodChannel + 1 个 EventChannel 通信，Dart 侧用 Riverpod 管状态、`shared_preferences` 存日程；Kotlin 侧用 `AtomicFile` 存通知/配置、Android Keystore 加密 API Key。

核心闭环：

```
系统通知 → Kotlin 采集/落盘 → 后台 AI 提取为结构化事件
        → Dart 启动/回前台时同步 → 自动导入新安排 / 匹配已有行程
        → 计算影响传播 → 生成重规划方案 → 用户确认 → 写回当天日程
```

另一条输入闭环：

```
分享图片 / 首页加号选图 → Kotlin ML Kit 本地 OCR → 复用模型配置整理成事件
        → Dart 弹窗核对 → 勾选确认 → 按日期写入日程（复用 PlanWrites）
```

包名 `ripple_app`（`pubspec.yaml`），Android `applicationId = com.ripple.itinerary`，版本 `0.1.8+9`。

---

## 1. 技术栈与平台边界

| 关注点 | 选型 | 位置 |
| --- | --- | --- |
| UI | Flutter，Material 3；统一从 `package:material_ui/material_ui.dart` 引入（而非 `flutter/material.dart`） | `lib/**` |
| 配色 | `dynamic_color` 读取系统动态色；无则用种子色 `0xff145668` | [main.dart](lib/main.dart) |
| 状态管理 | `flutter_riverpod` 3.x（`Provider` / `NotifierProvider` / `AsyncNotifierProvider.family`） | `lib/features/**` |
| 本地日程 | `shared_preferences`（`SharedPreferencesAsync`），按天一个 key | [plan_controller.dart](lib/features/itinerary/plan_controller.dart) |
| 通知与 AI | Kotlin `NotificationListenerService` + `HttpsURLConnection` | `android/.../kotlin/com/ripple/itinerary/` |
| 原生持久化 | `AtomicFile` + JSON；API Key 用 Android Keystore AES/GCM | 同上 |
| 原生 UI | Jetpack Compose + `io.github.kyant0:backdrop`（见 §11.1，当前未被 Dart 使用） | `BackdropViewFactory.kt` |

**平台差异**

| 能力 | Android | Web / 桌面 |
| --- | --- | --- |
| 日程、关系、看展示例、重规划 | ✅ | ✅ |
| 底部「设置」tab | ✅ | ❌ 隐藏（`defaultTargetPlatform == android` 才显示） |
| 通知读取 / AI 解析 / 通知收件箱 | ✅ | ❌（页面入口不可达，代码内也有 `kIsWeb` 守卫） |
| 图片识别日程（分享 / 加号选图） | ✅ | ❌（加号仍是直接新建表单） |
| 诊断日志页 | ✅ | ❌（仍可进入则显示“只在 Android 版可用”） |
| 中文字体 | 系统字体 | 加载 `assets/NotoSansSC-Subset.ttf` |

Android 侧要点：[AndroidManifest.xml](android/app/src/main/AndroidManifest.xml) 声明了 `RippleNotificationListener`（`BIND_NOTIFICATION_LISTENER_SERVICE`），并查询 `CATEGORY_LAUNCHER`（用于列出可读取的应用）。Gradle：JDK 17、`compileSdk` 跟随 Flutter、开启 Compose、依赖 `backdrop:1.0.6`。

版本基线：Dart SDK `^3.14.0`、`flutter_riverpod 3.3.1`、`material_ui 1.11.1`、`shared_preferences 2.5.5`、`dynamic_color 2.1.0`、`crypto 3.0.7`；README 记录使用 Flutter 3.50.1 / JDK 17 / Android SDK 36。

---

## 2. 目录结构（只列核心）

```
lib/
├── main.dart                           # 入口：ProviderScope + RippleApp + 主题
└── features/
    ├── itinerary/                      # 日程域（模型、算法、状态、页面）
    │   ├── itinerary.dart              # ItineraryTask / Timing / 优先级 / 冲突 / Planner 算法
    │   ├── plan_controller.dart        # SavedPlan / PlanRepository / PlanWrites / itineraryProvider
    │   ├── itinerary_page.dart         # 主页面（日程/关系/设置三 tab）+ 通知同步调度
    │   ├── task_editor.dart            # 添加/编辑/删除行程，接收通知草稿
    │   ├── micro_steps.dart            # 微步解析、前置关系校验和进度统计
    │   ├── micro_steps_page.dart       # 微步清单、AI 拆解与保存
    │   ├── micro_step_editor.dart      # 编辑动作、预计用时、精力和前置步骤
    │   ├── micro_planning.dart         # 当天可用空档、精力评分和微步时段校验
    │   ├── micro_plan_preview.dart     # 逐步预览时间、精力与未安排原因
    │   ├── micro_progress.dart         # 已投入时间和剩余估时
    │   ├── micro_continuation.dart     # 跨日排程、次日投影和占用检查
    │   ├── micro_review.dart           # 动态建议、预览与日程快照
    │   ├── review_page.dart            # 冲突与重规划方案对比、确认应用
    │   ├── habit_memory.dart           # 习惯记忆：改时样本、松紧反馈、学习与同成本档次级排序
    │   ├── habit_store.dart            # `ripple.habit.v1` 读写与 Provider
    │   ├── habit_feedback.dart         # 日程底部「有点紧／刚刚好／比较宽松」可选反馈卡
    │   └── day_picker.dart             # 日期选择与中文标签
    ├── notifications/                  # 通知域（解析结果、匹配、影响、导入、页面）
    │   ├── notification_inbox.dart     # AndroidNotice + NotificationInbox(Dart) 通道封装
    │   ├── notification_analysis.dart  # NotificationAnalysis / ExtractedEvent / EventKind
    │   ├── notification_event.dart     # 稳定 taskId、时间/日期解析
    │   ├── schedule_matcher.dart       # 通知事件 ↔ 已有行程匹配打分
    │   ├── notification_impact.dart    # 影响传播（复用 Planner）
    │   ├── notification_association.dart # 关联状态 + 链接持久化 Provider
    │   ├── notification_import.dart    # 自动导入、重复通知、待确认队列
    │   ├── notification_review_dialog.dart # 「已自动加入日程」复核弹窗
    │   ├── notification_inbox_page.dart# 最近通知列表 + 详情 + 影响预览
    │   ├── notification_model.dart     # 模型配置模型 + 通道封装
    │   └── notification_model_page.dart# AI 模型设置页
    ├── image_schedule/                 # 图片识别日程（OCR + AI + 确认导入）
    │   ├── image_schedule_channel.dart # 「ripple/image-schedule」通道封装
    │   ├── image_schedule_import.dart  # 稳定 taskId、按天写入（PlanWrites）
    │   ├── image_schedule_review_dialog.dart # 「识别到 N 项日程」确认弹窗
    │   └── image_schedule_flow.dart    # 选图/分享 → 解析 → 弹窗 → 写入
    └── settings/
        ├── settings_page.dart          # 设置主页（含开发调试开关）
        ├── notification_sources_page.dart # 允许读取通知的应用
        ├── diagnostic_log.dart         # 日志通道封装
        ├── debug_settings.dart         # 「阻断 API 发送」调试开关通道封装
        └── logs_page.dart              # 日志查看页

android/app/src/main/kotlin/com/ripple/itinerary/
├── MainActivity.kt                 # FlutterFragmentActivity：注册通道与平台视图
├── RippleNotificationListener.kt   # 通知监听服务；NotificationEntry/Record；Kotlin NotificationInbox
├── NotificationExtractor.kt        # 调度、HTTP 调用、提示词、返回校验、兜底解析
├── ScheduledAnnouncement.kt        # 本地正则兜底（“定于今天16:00进行版本测试”类通知）
├── ModelSettings.kt                # 模型地址/名称/API Key（Keystore 加密）
├── NotificationSources.kt          # 允许读取的应用 + 应用列表/图标
├── DiagnosticLog.kt                # 本机 JSONL 诊断日志
├── DebugSettings.kt                # 开发调试开关（阻断 API 发送）
├── ImageSchedule.kt                # 图片：分享/选图入缓存、ML Kit OCR、AI 提取
└── BackdropViewFactory.kt          # Compose 玻璃背景平台视图（已注册，Dart 未使用）

test/
├── itinerary_test.dart             # Planner：摘要、传播、循环、重叠、方案成本、优先级
├── core_flow_test.dart             # 端到端：示例→冲突→应用→重启；滚动/回前台行为
├── notification_flow_test.dart     # 通知：设置、自动导入、重复、关联选择、影响、聊天忽略
└── notification_model_test.dart    # 模型地址校验（HTTPS/禁止内嵌凭据）
```

**建议阅读顺序**：`main.dart` → `itinerary_page.dart` → `plan_controller.dart` → `itinerary.dart` → `schedule_matcher.dart` / `notification_impact.dart` → `notification_import.dart` → `notification_association.dart` → Kotlin `RippleNotificationListener.kt` / `NotificationExtractor.kt`。

---

## 3. 启动、导航与页面地图

`main()` 加载 Web 字体后 `runApp(ProviderScope(child: RippleApp()))`；`RippleApp` 用 `DynamicColorBuilder` + `MaterialApp`，`home: ItineraryPage()`，只支持 `zh_CN`。

```mermaid
flowchart TD
  A[RippleApp<br/>main.dart] --> B[ItineraryPage]
  B -->|底部 tab 0| S[日程视图<br/>_schedule]
  B -->|底部 tab 1| R[关系视图<br/>_relationships]
  B -->|底部 tab 2 Android| ST[SettingsPage]
  B -->|FAB / 点行程 / 关系项| TE[TaskEditor]
  B -->|FAB 二级菜单-图片识别 / 系统分享| IS[图片识别流程<br/>OCR → AI → 确认弹窗]
  B -->|查看冲突| RV[ReviewPage]
  B -->|铃铛 Badge| NI[NotificationInboxPage]
  ST --> NS[NotificationSourcesPage]
  ST --> NI
  ST --> NM[NotificationModelPage]
  ST --> LG[LogsPage]
  NI --> ND[通知详情<br/>_NotificationDetail]
  ND -->|新增事件 加入行程| TE
  ND -->|对比重规划方案| RV
  RV -->|applyOption 写回| B
```

### 3.1 页面与路由

| 页面/组件 | 文件 | 如何进入 | 职责 | 依赖 |
| --- | --- | --- | --- | --- |
| `ItineraryPage` | [itinerary_page.dart:20](lib/features/itinerary/itinerary_page.dart#L20) | App 首页 | 三 tab 主框架、日期切换、时间轴、关系列表、通知同步与自动复核调度、冲突入口 | `itineraryProvider(day)`、`notificationAssociationsProvider`、`NotificationInbox.changes` |
| `_schedule` 日程视图 | `itinerary_page.dart:371` | tab 0 | 顶部摘要卡、冲突卡、已应用方案卡、示例“模拟晚到”、时间轴（`_TimelineRow` + `_TrackPainter`） | `PlanController.planner.analyze` |
| `RelationshipView` 关系视图 | [relationship_view.dart](lib/features/itinerary/relationship_view.dart) | tab 1 | 切换前置图、列表、人物、地点与冲突，定位行程并编辑，查看关联事件 | `SavedPlan.tasks`、`ItineraryGraph` |
| `_empty` 空态 | `itinerary_page.dart:522` | 无行程 | 引导「创建看展示例」 | `PlanController.addExample` |
| `TaskEditor` | [task_editor.dart:29](lib/features/itinerary/task_editor.dart#L29) | FAB / 点行程 / 通知详情「加入行程」 | 新建、编辑、删除；日期/时间/时长/地点/参与人/时间约束/优先级/前置行程/转场；`TaskDraft` 支持从通知预填 | `itineraryProvider(day)`、`PlanController` |
| `ImageScheduleReviewDialog` | [image_schedule_review_dialog.dart:14](lib/features/image_schedule/image_schedule_review_dialog.dart#L14) | 图片 OCR + AI 完成后 | 展示识别摘要、逐项勾选、展开 OCR 原文；返回选中的事件 | `ExtractedEvent` |
| `ReviewPage` | [review_page.dart:7](lib/features/itinerary/review_page.dart#L7) | 「查看冲突」/ 通知详情「对比重规划方案」 | 展示冲突、方案单选与逐项 diff、确认应用 | `PlanController.applyOption` |
| `NotificationInboxPage` | [notification_inbox_page.dart:19](lib/features/notifications/notification_inbox_page.dart#L19) | 设置→查看最近通知；主页铃铛 | 通知列表、状态摘要、下拉刷新并重算关联；`associationsFirst` 时把待核对项排前 | `NotificationInbox`、`notificationAssociationsProvider` |
| `_NotificationDetail` | `notification_inbox_page.dart:233` | 点通知 | 原文 + AI 结果卡；新增事件“加入行程/已加入·查看行程”；变更事件关联、影响预览、重规划入口 | 同上 + `notificationImpact` |
| `_ImpactPreview` | `notification_inbox_page.dart:573` | 详情内 | 逐步展示「原定/变动前最早/预计最早」、原因、时间风险 | `NotificationImpact.steps` |
| `NotificationReviewDialog` | [notification_review_dialog.dart:11](lib/features/notifications/notification_review_dialog.dart#L11) | App 启动/回前台自动弹（有待确认） | 自动加入项开关（保留/删除）；重复通知选“保持现状/改为通知时间/另加一项” | `PendingAddition`、`ImportDecision` |
| `SettingsPage` | [settings_page.dart:13](lib/features/settings/settings_page.dart#L13) | tab 2（仅 Android） | 权限提示 + 通知（应用开关/最近通知/系统权限）+ AI 模型 + 开发（阻断 API 开关/日志） | `NotificationSources`/`NotificationInbox`/`NotificationModel`/`DebugSettings` 四个通道 |
| `NotificationSourcesPage` | [notification_sources_page.dart:10](lib/features/settings/notification_sources_page.dart#L10) | 设置→允许读取通知的应用 | 总开关、逐应用开关、搜索、图标；保留已卸载但曾选中的应用 | `NotificationSources` |
| `NotificationModelPage` | [notification_model_page.dart:6](lib/features/notifications/notification_model_page.dart#L6) | 设置→AI 模型设置；通知详情无模型时 | 填写 HTTPS 地址、模型名、API Key；地址不变可留空密钥；移除配置 | `NotificationModel` |
| `LogsPage` | [logs_page.dart:8](lib/features/settings/logs_page.dart#L8) | 设置→开发→日志 | 查看模型请求/返回、展开、复制、清空、下拉刷新 | `DiagnosticLog` |

### 3.2 非页面但关键的 UI 行为

- **通知同步调度**：`ItineraryPage.initState` 监听 `NotificationInbox.changes`；`AppLifecycleListener.onResume` 触发 `_syncNotifications(review: true)`；`onShow` 把日期拉回“今天”（测试明确覆盖）。同步期间用 `_syncingNotifications/_syncAgain` 合并重入。
- **图片入口**：Android 上加号是二级菜单（图片识别日程 / 手动添加），点空白处或滚动收起；其他平台保持单按钮。分享入口由 `MainActivity` 的 `ACTION_SEND image/*` 接收，`singleTask` 保证复用同一实例，复制到缓存后通过 EventChannel 通知 Dart；`_prepareImageShares` 先探测通道再订阅，避免测试环境打开不存在的 EventChannel。
- **图片解析流程**：选图或取分享路径 → `ripple/image-schedule.analyze`（原生 OCR + AI）→ 全屏进度弹窗（`PopScope(canPop: false)`）→ 确认弹窗 → 经 `PlanWrites` 写入对应日期 → 跳到最早那天并刷新。
- **调试阻断**：设置页「开发 · 阻断 API 发送」打开后，原生两条 AI 链路都在写完请求日志（提示词、参数、OCR/通知原文）后立即中止，不建立网络连接；首次打开会弹标准说明弹窗。
- **自动导入复核**：`_reviewImports()` 只在路由是当前页时弹 `NotificationReviewDialog`，避免与通知详情冲突。
- **忙碌态**：`_working`（主页）、`_saving`（编辑/方案）、`_busy`（设置页）在异步写期间禁用交互，防重复提交。
- **滚动时隐藏 FAB**：`_duringRest` 用 `Visibility(maintainSize: true)`，保证摘要/冲突卡位置稳定（测试覆盖）。
- **布局约定**：`maxWidth` 640（设置/通知/日志）、630（方案页）、560（编辑/模型）、590（底部按钮）；主页左右留白按屏宽居中（`sideInset`）。
- **日期/时间文案**：`clockTime()` 支持“次日/N 天后”；`planDayLabel()` 输出“YYYY年M月D日”。

---

## 4. 数据模型与状态容器

### 4.1 日程域（`itinerary.dart`）

| 类型 | 关键字段/方法 | 说明 |
| --- | --- | --- |
| `ItineraryTask` | `id,title,start,duration,location,timing,priority,people,transfer,after`；`end`、`reschedule()`、`toJson/fromJson` | `start` 为当天 0 点起的分钟数；`after` 是前置行程 id；`transfer` 为前置结束后转场分钟 |
| `Timing` | `flexible(可调整) / reservation(预约时段) / fixed(固定时间)` | 重规划时只移动 flexible；fixed 的开始/时长必须保持 |
| `TaskPriority` | `high/normal/low` | 方案成本同分时按优先级分桶比较；旧数据默认 normal |
| `TaskConflict` | `task, earliest, issue, predecessor`；`summary` | `TaskIssue.dependency/overlap/beyondDay`，summary 是中文解释文案 |
| `PlanAnalysis` | `conflicts, earliestStarts, latestStarts, limits` | `earliestStarts` 为每项行程按依赖计算的最早开始 |
| `ReplanOption` | `title, description, tasks` | 一套完整替代日程 |
| `Planner` | `example()`、`summaryTitle()`、`analyze()`、`options()`、`_replanCost()` | 纯函数式领域算法，无 IO |

`Planner.example()` 包含三件事。14:00 集合，14:30 进入展馆参观 120 分钟，17:00 乘车返程。两段转场分别为 10 分钟和 20 分钟。

**单日关系图** 由 [ItineraryGraph](lib/features/itinerary/itinerary_graph.dart) 从已保存的行程生成。按连通分量和最长前置路径分层，保留独立行程。边的余量等于后项原定开始时间减去前项最早完成时间和转场时间。人物和地点索引忽略大小写、首尾及重复空白，仅用于分组和核对。

[GraphCanvas](lib/features/itinerary/graph_canvas.dart) 在可缩放画布中绘制节点、方向和时间余量。点选后分别遍历所有上游和下游，跨层边从外侧绕行。[关系编辑与试算](lib/features/itinerary/relationship_dialogs.dart) 将后继设为不可选，保存时 `PlanController.updateDependencies` 在串行写入中核对计划快照，再由 `Planner.analyze` 校验所有依赖。试算比较变动前后的最早开始时刻，并检查推迟的行程是否与其他安排重叠。图谱和试算不另存副本。

#### 微步拆解 V1

从时间轴行程右侧的清单图标或编辑页的「保存并拆解微步」进入。点击「AI 拆解」后，Android 通过 `ripple/event-analysis` 的 `microSteps` 方法传递行程名称和时长，沿用模型设置、敏感内容检查、调试阻断和日志。也可手动添加，按动作名称在本机预估精力。点步骤编辑，勾选完成，最后点「保存微步」写入本地。

`ItineraryTask.steps` 可省略，旧行程默认为空。每一步记录动作、分钟数、`TaskEnergy`、前置步骤和完成状态。编号从 1 开始，只允许引用更早的步骤。删除时解除直接关联，并重排编号。AI 返回值通过校验后作为待保存的草稿，所有步骤初始为未完成。

`PlanController.saveSteps` 校验行程快照，保留当天方案和通知记录。微步超时仅提示，改期和跨天移动保留清单及进度。回归测试见 [micro_steps_test.dart](test/micro_steps_test.dart)。

#### 微步拆解 V2

清单中点「智能安排」，可先看各步起止时间、整个时段的最低精力预测和待安排原因。选择「确认并保存」后，清单和时间一起写入本地。首页「微步安排」按时间汇总当天各行程的待执行微步。清单里可重新安排，或清除时间后点击「保存微步」。

- 排程在本机完成。可调整行程可使用当天空档和原时段，受前后行程和转场约束。固定时间及预约只使用原时段。排程避开睡眠、午休、其他行程及其已安排微步，从当前分钟之后开始，未来日期按完整一天计算。
- `MicroPlanner.plan` 比较清单顺序、按时长和按精力排序的候选方案，前置步骤优先。先向前找能放下的步骤，再倒推最晚开始时间，为后续步骤预留空间。优先安排更多步骤，同等数量下比较精力缺口、等待和空档利用情况。这是启发式搜索。
- 使用精力潮汐的作息、分维度反馈和本机记忆。每个候选在安排后复算整日负荷。12 步以内还会逐步更新曲线。首页精力卡使用已排微步替代该行程的整块负荷，日程本身仍保留原时段，整日重规划沿用行程级模型。
- `MicroStep.start` 是可选的当天分钟数。保存前复核全天快照和当前时间。已完成的步骤退出时间表。新增行程占用微步时段时，冲突步骤及受影响的后续步骤恢复待安排。跨天保留清单及进度，清除旧日期的时段。详见 [micro_planning_test.dart](test/micro_planning_test.dart)。

#### 微步拆解 V3

在微步清单点击计时器图标，录入累计已投入时间。剩余估时会随投入量变化，也可改成实际还需要的分钟数。剩余为零时，可确认完成。选择「按进度重排」预览未完成步骤，点「确认并保存」一起保存进度与新时段。点「保存微步」只保存当前清单，不采用建议。

- `MicroStep.minutes` 保留原估时，`spent` 记录实际累计投入，`left` 可覆盖未完成步骤的估时。已完成步骤的剩余时间为零。勾选完成不会虚构投入时长。清单在进度更新、计划时间已过或时段失效时给出建议，打开期间每分钟及回到前台时刷新。
- `MicroPlanner.continuePlan` 先排原日期，再用次日作息、精力和日程尝试放入剩余步骤。只允许无当天后继行程的灵活任务跨天，可在预览关闭续排。单步需完整放入连续空档，最长规划到原日期的次日。前置步骤排到了前一天仍需实际完成，才能勾选后续步骤。
- `start` 相对原日期零点计分钟。0–1439 在原日期，1440–2879 在次日。唯一的清单保存在原行程中，次日通过 `carriedSteps` 读取前一天的续排时段，纳入首页、精力曲线与后续微步的空档检查。次日新增行程冲突时显示提示，允许回原清单重排。清除时间、删除和完成均同步更新两个日期。
- 保存时在 `PlanWrites` 队列中重新校验预览涉及的原日期及相邻日期，复核开始时间和次日占用，再写入原日期。日程级重规划把整项任务移到次日时仍保留进度并清除旧时间。回归测试见 [micro_continuation_test.dart](test/micro_continuation_test.dart)。

### 4.2 持久化模型（`plan_controller.dart`）

| 类型 | 说明 |
| --- | --- |
| `SavedPlan` | 当天 `tasks` + `appliedTitle`（已应用方案名）+ `appliedNotices`（已应用的通知事件 id 集合） |
| `PlanRepository` | 按天读写 `ripple.plan.v2.<yyyy-MM-dd>`；把旧版 `ripple.plan.v1` 一次性归入 `ripple.plan.legacyDay`（首次升级为当天） |
| `PlanWrites` | 串行队列，所有“整份替换某天日程”的写入（编辑、导入、复核、应用方案）都经它排队 |
| `PlanController` | `AsyncNotifier<SavedPlan>`，family key 为 `DateTime`；`build()` 读取并 `analyze`；暴露 `addExample/saveTask/addImportedTask/deleteTask/applyOption` |

**Provider 一览**

| Provider | 类型 | 用途 |
| --- | --- | --- |
| `planRepositoryProvider` | `Provider<PlanRepository>` | 日程存储（测试可 override 内存实现） |
| `planWritesProvider` | `Provider<PlanWrites>` | 写串行化 |
| `itineraryProvider(day)` | `AsyncNotifierProvider.family` | 某天日程状态 |
| `notificationLinkStoreProvider` | `Provider` | 通知↔行程链接持久化 |
| `notificationAssociationsProvider` | `NotifierProvider<Map<String, NotificationAssociation>>` | 所有通知事件的关联/影响/已应用状态 |
| `notificationImportStoreProvider` | `Provider` | 待确认/已导入/已提醒集合 |
| `notificationImporterProvider` | `Provider<NotificationImporter>` | 自动导入器（写日程后 `invalidate` 对应 `itineraryProvider`） |
| `imageScheduleImporterProvider` | `Provider<ImageScheduleImporter>` | 图片确认后按天写入（同样经 `PlanWrites`，写后 `invalidate`） |

### 4.3 通知域

| 类型 | 字段 | 来源 |
| --- | --- | --- |
| `AndroidNotice` | `key,packageName,source,title,text,postedAt,utcOffsetMinutes,automatic,sensitive,retrying,error,analysis` | Kotlin `inbox` 返回的 Map |
| `NotificationAnalysis` | `summary, events[]` | 模型返回的 JSON |
| `ExtractedEvent` | `kind,title,date,time,originalDate,originalTime,delayMinutes,durationMinutes,location,originalLocation,people,activity,tentative,reference,evidence` | 模型返回的单个事件 |
| `EventKind` | `newEvent(新增安排)/changed(行程变更)/delayed(迟到或延误)/cancelled(行程取消)` | 模型 `kind` 字段（`new` 特判映射） |
| `ScheduleCandidate` | `day, task, evidence[]` | 匹配结果 |
| `NotificationAssociation` | `candidates,target,impact,dismissed,applied`；`needsChoice/needsAttention` | 每个通知事件的关联状态 |
| `NotificationImpact` | `steps[], alerts[], replanningStart` | 影响传播结果 |
| `PendingAddition` | `key,id,day,title,start,currentStart,duration,location,source,kind` | 待复核项（`added` / `repeat`） |
| `ImportDecision` | `keep/remove/updateTime/addCopy` | 复核弹窗决策 |

**稳定 id** 由 [notificationTaskId](lib/features/notifications/notification_event.dart#L11) 生成。默认值为 `notice-` 加上 `[notice.key, kind, title, date, time, reference, evidence]` 的 SHA-256 摘要。手动输入和分享文本拆成多项时，每一项的哈希输入末尾还会追加原文中的序号 `source_index`，使相同的两段文字也能分别核对。编辑时沿用原有的 `stable_id`。通知详情和自动导入共用同一套标识。

**文本解析** 在手动填入或首次打开分享文本时直接调用已配置模型，默认传入空的行程列表。用户点「附带行程」时才打开 `EventContextDialog`。`EventUnderstanding` 为所选日程分配临时编号，通过 `ripple/event-analysis` 的 `analyze` 方法调用 `NotificationExtractor.analyzeText`。此路径复用模型配置、HTTPS 客户端和事件校验，独立于系统通知授权及自动重试队列。原生层不记录此请求的内容。Dart 端验证原文依据，按本次映射解析 `candidate_refs`。未知编号、错误日期或伪造原文会使整批结果退回现有表单。经用户保存后，`ai_candidates` 只为本地匹配提供候选，`ScheduleMatcher` 对 `ai_review` 事件关闭自动关联。相对延误使用用户选中的行程时间计算。

### 4.4 图片域（`features/image_schedule`）

| 类型 | 字段/方法 | 说明 |
| --- | --- | --- |
| `ImageScheduleAnalysis` | `text, analysis` | OCR 原文 + 复用通知的 `NotificationAnalysis` |
| `ImageScheduleFailure` | `code, message` | 原生错误码（`model_missing`/`no_text`/`network`/`http_*` 等） |
| `ImageScheduleChannel` | `pick()/consumeShared()/analyze(path)`、`shares` | `ripple/image-schedule` 的 Dart 封装 |
| `ImageScheduleImporter` | `add(imageText, events)` | 计算稳定 id 并按日期写入；返回 added/skipped/days |
| `ImageImportResult` | `added, skipped, days` | 导入结果，用于提示并跳转到最早一天 |

**稳定 id**：`imageTaskId` = `image-` + SHA-256(`[sha256(OCR 文本), title, date, time, duration, location]`)。同一张图再次识别不会重复加入。

---

## 5. 核心流程

### 5.1 通知采集 → AI 解析（Kotlin，通常无需 App 前台）

```mermaid
sequenceDiagram
  participant OS as Android
  participant L as RippleNotificationListener
  participant IB as NotificationInbox (Kotlin)
  participant EX as NotificationExtractor
  participant API as Chat Completions
  participant DL as DiagnosticLog
  OS->>L: onNotificationPosted
  L->>L: capture（标题/正文/应用名/时间/时区偏移）
  L->>IB: store()
  IB->>IB: 按 NotificationSources 过滤，写 notifications.json
  IB-->>EX: wake()
  EX->>EX: 校验权限/总开关/所选应用/网络/模型配置
  EX->>EX: 记录请求日志（提示词参数，不含 Key）
  EX->>API: POST {base}/chat/completions（JSON mode）
  API-->>EX: choices[0].message.content（JSON 字符串）
  EX->>EX: validate() 严格校验 + fillEmptyResult() 兜底
  EX->>DL: 记录返回日志
  EX->>IB: complete(analysis)
  IB-->>Flutter: EventChannel ripple/notifications/changes
```

关键实现：

- **采集**（`RippleNotificationListener.capture`）：忽略自家包与 `FLAG_GROUP_SUMMARY`；标题优先 `EXTRA_TITLE_BIG`；正文依次取 MessagingStyle 最后一条 / `EXTRA_BIG_TEXT` / `EXTRA_TEXT_LINES` / `EXTRA_TEXT`；标题≤500、正文≤4000、应用名≤200，截断时避免拆半个代理对。服务连接时（`onListenerConnected`）还会把系统当前仍活动的通知作为快照一并入库。
- **验证码保护**：`NotificationEntry.sensitive` 用正则识别“验证码/OTP/一次性密码”等，敏感通知**不送模型**，仅在本地收件箱可见。
- **收件箱**（Kotlin `NotificationInbox`）：`noBackupFilesDir/notifications.json`，最多 50 条、保留 7 天；同一 `key` 内容相同再次投递只发变更信号不覆盖分析；权限丢失时删除文件；读取时对空 `events` 的旧结果尝试 `fillEmptyResult` 补齐。
- **调度**（`NotificationExtractor`）：单线程 `ScheduledThreadPoolExecutor`，`wake()` 立即调度；失败重试 5s/30s/120s（`retryAt = Long.MAX_VALUE` 表示不再重试）；每次只处理一条到期记录，处理完再 `wake`；网络恢复回调也会 `wake`。
- **调用**：仅 HTTPS，禁止 userInfo/query/fragment；路径已是 `/chat/completions` 则复用，否则追加；`response_format=json_object`；`api.deepseek.com` 额外关闭 thinking；连接 8s / 读 40s；响应上限 256KB；不跟随重定向；`Authorization: Bearer`。
- **校验**（`validate`）：只允许 `summary`+`events`；summary 非空≤240 字；events≤8；kind 必须四类之一；title 空白时用 `activity` 补；title 与通知标题相同时按“正文是否出现”决定用 activity 还是保留并记 note；evidence 必须是通知原文（先去空白/标点宽松比对）；日期 `YYYY-MM-DD` 且可解析；时间 `HH:MM`；delay/duration 1–10080；people≤8 且必须出现在原文；地点超 64 字截断；多余字段丢弃并写日志。
- **兜底**（`ScheduledAnnouncement` + `fillEmptyResult`）：仅当模型返回 `events: []` 且通知非敏感时，用本地正则识别“现定于/定于/将于/安排在/请于 + 今天/明天/后天/显式日期 + 时段 + 时刻 + 进行/召开/… + 含活动关键词的标题”，最多 8 条；含“取消/延期/改期”等变更词时整体放弃。
- **调试阻断**：`extract()` 在 `logRequest()` 之后检查 `DebugSettings.blockApi(context)`；开启时抛 `ExtractionFailure`，`drain()` 将该记录标记为不可重试（不会反复写日志），HTTP 请求不会发出。日志里已有完整提示词和参数。

### 5.2 启动/回前台：同步 → 自动导入 → 关联 → 影响（Dart）

```mermaid
sequenceDiagram
  participant UI as ItineraryPage
  participant IN as NotificationInbox (Dart)
  participant IM as NotificationImporter
  participant AS as NotificationAssociations
  participant M as ScheduleMatcher
  participant P as PlanRepository
  UI->>IN: read()
  IN-->>UI: authorized + entries[]
  UI->>IM: sync(inbox)
  IM->>P: load(day) / save(day) 新事件
  UI->>AS: refresh(inbox)
  AS->>M: match(notice,event,day,plan)
  M-->>AS: candidates + automatic?
  AS->>P: load(day)（有链接时）
  AS-->>UI: target / impact / applied / dismissed
  UI->>UI: SnackBar「N 条通知需要核对关联行程」
  UI->>UI: 有待确认项则弹 NotificationReviewDialog
```

**自动导入规则**（`NotificationImporter._sync`）：

1. 仅处理 `kind == newEvent` 且能解析出具体 `time` 的事件（`eventMinutes`）。
2. 日期取 `event.date`，否则取通知本地接收日。
3. 若该 id 未导入过：读当天计划，若已存在同 id 任务则只记为已处理；否则追加一个 `Timing.flexible` 任务（时长/地点/参与人来自事件），写入 `pending(added)`。
4. 若该 id 已导入但当前时间与通知时间不同：生成 `pending(repeat)`，key 为 `repeat:<id>@<通知start>@<当前start>`，同一组合只提醒一次。
5. 同步结束且 `review == true`（启动、回前台）或出现新提醒时，`_reviewImports()` 立即用 `NotificationReviewDialog` 消费待确认队列；选择“稍后”则保留到下一次。用户提交后 `resolve()` 执行删除/改时间/复制。注意：Kotlin 收件箱按接收时间倒序，Dart 同步时再 `reversed`，即**从旧到新**处理。

**关联规则**（`NotificationAssociations.refresh` + `ScheduleMatcher`）：

- 只对非 `newEvent` 的事件建立关联。
- 已有链接：任务不存在时若 `appliedNotices` 含该 id → `applied`，否则回到待选择；任务存在则重算影响。
- 无链接且匹配器给出 `automatic` → 保存链接（`day + taskId`）。
- 匹配器给出多个候选 → `needsChoice`，详情页弹选择；用户可选“忽略关联”（写入 `null`，以后显示已忽略）。
- 影响需要关注（`impact.needsAttention`）或需要选择时计入铃铛 Badge 与列表排序。

**匹配打分**（[schedule_matcher.dart:44](lib/features/notifications/schedule_matcher.dart#L44)）：

| 证据 | 分值 | 说明 |
| --- | --- | --- |
| 行程编号一致 | 12 | `reference` 出现在通知标题/正文，且标题包含它 |
| 人物一致 | 5 | 事件 people 与任务 people/标题交叉命中，或任务人员出现在原文 |
| 活动名称一致 | 5 | 归一化后相等，或长度≥3 时包含 |
| 活动类型相近 | 2 | 内置 6 组别名：看展/集合/评审/聚餐/航班/火车 |
| 地点一致 | 4 | 原地点归一化后完全相等 |
| 原时间一致 | 4 | `original_time` 与任务 start 相同 |
| 同一时段 | 1 | 凌晨/早上/上午/中午/下午/傍晚/晚上 |
| 时间不符 | −4 | 有 `original_time` 但不等于任务 start |

`strong` 条件：编号命中；或时间相符（或未知）且（活动名命中、或人物命中且活动具体、或时间+地点同时命中）。`automatic` 需 `strong` 且（唯一候选或领先第二名 ≥3 分）。

**日期推断**（`ScheduleMatcher.dayOf`）：优先 `original_date`；无相对词且为取消类时用 `date`；否则用通知本地接收日 + “昨天/今天/明天/后天”偏移。注意：**改期类若模型没给 original_date，会落在接收日**。

**涟漪传播**　[图谱试算](lib/features/itinerary/itinerary_graph.dart) 和 [通知预览](lib/features/notifications/notification_impact.dart) 共用 [RippleForecast.compute](lib/features/itinerary/ripple_forecast.dart)。

1. Planner.analyze 按前置关系计算每项最早开始时刻，多个前置取最晚就绪时刻。逆序计算最晚开始时间，取当日结束、固定或预约时刻、各后继最晚开始减去转场和当前时长中的最小值。limits 记录限制来自哪项行程，空值表示当日边界。
2. 试算沿源任务及其后继重新计算最早时刻。每步的 delta 是相对变动前最早时刻的变化，slack 是原最晚时刻减去试算时刻。trace 展示源头、时间改变的行程和缓冲吸收点。预约和固定时间被突破时保留预计到达时间，供用户判断风险。
3. 对变动前后两组预计时段分别检查独立行程的重叠，按无序 ID 对保留新增或重叠分钟数增加的冲突。共同参与人和地点提供核对线索。affectedIds 包含源头、时间改变的行程及受波及的重叠双方。
4. 取消和未明确时间的跨日变动沿后继列出待核对项。通知仅对时间明确、同日、地点不变的可调整行程开放重规划。

### 5.3 重规划与写回

图谱试算和通知详情通过 Planner.replanChange 传入原日程和变更时间。延误把新时间作为下界，明确改期锁定新时间。日程页的全日冲突处理仍由 Planner.options 负责。

- 局部搜索对照原计划，只处理新增或变化的冲突。settle 顺延受阻的可调整行程，遇到独立重叠时尝试移到对方之前或之后，按反向时限剪枝，再检查调整造成的新冲突。广度优先搜索最多检查 64 个队列位置。
- 看展示例另有两种演示方案，分别为改到 15:00 入场和看完再会合。其余预约保留原时间。
- 按改动行程数、开始时间绝对偏移总和、额外操作数依次升序排列。时长、转场、地点、前置关系各算一次额外操作。同分再按高、普通、低优先级比较改动量，最多显示三项。
- ReviewPage 确认前只预览。PlanController.applyOption 依次核对通知去重、磁盘快照、任务集合与固定时段，再重新计算冲突。只有类型、预计时间和关联行程内容均未变的原有冲突可以保留。
- [传播测试](test/ripple_forecast_test.dart) 包含随机依赖图对照、分支汇聚、硬时限、跨日边界、二次冲突和局部重规划。图谱交互及写回保护见 [图谱测试](test/itinerary_graph_test.dart)。

#### 5.3.1 第二版传播与全日求解

**多源合并**　[RippleForecast.simultaneous](lib/features/itinerary/ripple_forecast.dart) 对所有源共用一次变更前的日程，按依赖顺序取新开始下界和所有前置就绪时刻的最大值。一个源也是另一源的后继时，两个下界取最大值。

**概率模型**　[RippleScenarios](lib/features/itinerary/ripple_scenarios.dart) 枚举最多 5 个独立二元延误源的 32 种组合，跳过零概率组合。组合权重等于其中发生项概率与未发生项补概率的乘积。每个组合内只要出现新增或加重的独立重叠、固定或预约时间延误加重、跨日延误加重，就计入一次冲突概率。各行程的平均延误为所有组合的正向变化分钟数加权和。重规划采用全部延误发生的情景。

**关系提醒**　对于无前置关系且原本先后安排的行程，共同参与人权重默认 0.6，同一地点默认 0.4，相加以 1 为上限。用上游延误除以原始空档分钟数（分母至少为 1），上限为 1，乘以关系权重并按场景概率求均值，最后乘 100 显示提醒分数。该分数只参与核对顺序。两个权重可在试算页调整。

**全日搜索**　[DayOptimizer](lib/features/itinerary/day_optimizer.dart) 采用整数分钟上的分支定界。固定时间、预约、时长、前置、转场和当天边界保持不变。延误源有开始下界，明确改期可锁定。所有时段须通过 Planner 的全日校验。先最小化变动行程数，再最小化开始时间总绝对偏移，同分时依次减少高、普通、低优先级行程的偏移量。

- 每个分支按依赖与已选择的先后顺序收紧开始时间上下界。每项取区间中离原定时刻最近的一点，得到成本下界。对端点互不相交的冲突对，可额外累加必需的最少位移和改动项数。
- 违反先后约束时把前项可选区间切成两个互斥整数区间。独立行程重叠时分别搜索两种先后次序。这些分支覆盖所有可行安排。下界无法改进已有方案时剪枝。
- 搜索栈清空后才能报告最优或无解。默认最多检查 20,000 个分支，时间预算 700 毫秒，在分支间检查。预算用完则返回当前可行解或未决状态。Android 使用 Flutter compute 在后台计算。全日求解与允许修改演示预约的局部候选分开展示。

**验证**　[第二版测试](test/ripple_v2_test.dart) 在 120 组随机三任务问题上独立穷举每项最后 8 分钟内的开始时刻，与求解器逐组比较可行性和完整成本向量。执行 dart tool/benchmark_ripple.dart 可复现以下合成日程对照。每组含 30 个有冲突的日程，使用固定随机种子、不含演示特例。局部方案取第一版排序首项。改善指改动项数减少，或改动数相同时总偏移减少。

| 每日行程 | 局部找到方案 | 全日找到方案 | 全日已证明最优 | 两者均有解且全日改善 |
| --- | ---: | ---: | ---: | ---: |
| 4 | 30 | 30 | 30 | 6 |
| 8 | 21 | 30 | 30 | 14 |
| 12 | 6 | 30 | 26 | 4 |
| 汇总 | 57 | 90 | 86 | 24 |

本次 Windows 本机运行的 12 项组，局部与全日求解耗时中位数分别约 0.75 和 4.15 毫秒。随机生成规则、设备负载和搜索预算都会影响实验结果。

#### 5.3.2 精力潮汐与候选方案

- `energy.dart` 为每个本地日计算 1,440 个分钟值。可调整任务保存可选的 `energy` 属性，未指定时按名称推断。作息和反馈分开存入 `ripple.energy.profile.v1` 与 `ripple.energy.feedback.v1.YYYY-MM-DD`。手动点 AI 推荐才调用 Android 的 `ripple/event-analysis.energy`，发送任务名称和时长。试算和求解不请求模型。
- `EnergyInput.projection` 对原日程和变更日程分别求最早开始时间，用同一份反馈重新计算整天的疲劳与恢复。即使时间延误已被空档吸收，后续各项包括独立任务仍然会重新评估。重叠中的消耗按高负荷计算，专注不足分钟数按任务分别累计。跨日只展示当天部分。
- `EnergyInput.evaluate` 逐分钟累计正缺口 `max(0, 专注需求 - 精力)`，按高、普通、低优先级分别乘 3、2、1。界面将累计缺口除以 60 显示分·小时。评分保留分·分钟，并为最长连续高负荷超过 60 分钟的部分每分钟加 12。均衡策略再加改动成本，按每项 180、每分钟偏移 3、每次额外编辑 120 计入，高和普通优先级另加相应偏移与编辑数的 2 倍和 1 倍。以上为可调的启发式参数。
- `ReviewPage` 保留已有局部方案。全日优化由 `DayOptimizer` 先求时间可行解，`EnergySearch` 以此为起点尝试互换、15 分钟网格和临近行程边界，最多两轮、160 次候选评估。每次检查时间下界、锁定项、清醒区间，并重新运行 `Planner.analyze`。仅保留改善精力评分的调整，合并三种偏好的代表方案。全日最优标记只描述原时间目标。可行性和精力均无改善时保留原计划。
- 对比页切换策略、查看明细和返回均不保存。用户确认后经 `PlanController.applyOption` 核验计划快照并串行写入。测试见 `test/energy_test.dart`、`test/energy_v2_test.dart`。

#### 5.3.3 多维精力与本机习惯学习

- `TaskEnergy.also` 可选第二维度。每分钟分别计算三项疲劳和恢复。主维度与明确指定的第二维度按完整负荷计算，社交任务对脑力的附带消耗为 60%，其余附带消耗为 15%，日常任务在每个维度分摊 50% 的标称负荷。重叠时每项取较大负荷，恢复仅在没有工作负荷时生效。综合值是三项最低值。每项任务的缺口按所需维度的最低值计算，连续高负荷时长也按维度分别计算后取最长值。
- `EnergyLog` 沿用原日期键。原分钟键保存综合反馈，`mental@540` 等键保存单项反馈，`expected@540` 保存首次记录这一分钟时未引入反馈或习惯的三项估计。旧记录缺少估计值时使用作息基线。精力记录和习惯不随任务负荷推荐发给模型。
- `EnergyMemory.learn` 以目标日和今天中较早者为窗口右界，排除右界及以后日期。每个维度每个四小时时段先计算每日平均残差，单次残差限制在 ±35 分。若同类日期满 3 天则仅使用同类，否则用全部日期。满 3 天后以每日残差总和除以样本天数加 4，四舍五入后限制在 ±12 分。清醒时修正基线，再应用实时反馈。每个候选共用同一份记忆快照。
- 校准开关、单条停用和重学截止日保存在 `ripple.energy.learning.v3`。规则由历史记录派生，重学保留原始反馈。精力记忆当前只服务精力曲线、试算和重规划。回归测试见 `test/energy_v3_test.dart`。

#### 5.3.4 轻量习惯记忆（`habit_memory.dart` / `habit_store.dart` / `habit_feedback.dart`）

- 独立存储键 `ripple.habit.v1`，与精力反馈、作息、日程分开；基础字段为 `{enabled, days: {yyyy-MM-dd: {moves: {taskId: {kind, from, to}}, tightness}}}`。基础字段存日期、任务 id、活动大类（沿用 `TaskEnergy.kind`）、起止分钟和松紧反馈，不存标题正文，不联网。`HabitMemory.pruned` 随写入保留最近 28 天。关闭开关停止记录与影响；清除只清 habit 数据。
- 采样：只有 `TaskEditor` 保存已有行程（`saveTask(..., userReschedule: true)`）才可能记样本；要求起止时段不同、任务保持可调整、类别未变、离开的原时段在保存后的日程里仍可行、新日程与该任务无冲突，否则不记。每（日、任务）只留一条，`from` 保留首次起点，改回原起点即撤销样本；删除任务同时删样本。`applyOption`、通知导入、图片导入、演示按钮和草稿导入都不记。
- 学习（`HabitMemory.learn`，窗口为 `min(today, target)` 往前 28 天，含端点）：按类别对改时的目标时段投票，同类别同日目标不一致则该日不投票；至少 3 个有效投票日且某时段严格过半才生效。松紧按日单独计，至少 3 天且「有点紧」严格过半才 `preferSpace`；宽松不偏向加任务。
- 留白量 `habitRestGap`：清醒时段内、被任务或必要转场（`after` 非空且 `transfer > 0`）隔开的内部空闲分钟总和；起床到首项、末项到入睡不计，睡眠不计；任务越出清醒时段返回 `null`，此类候选不会因习惯获得提升。
- 排序（`rankOptionsWithHabit`）：仅对 `ReviewPage` 时间模式下候选列表中、与原始第一名 `_replanCost` 成本向量完全相同的同档候选做次级排序（不生成候选、不重跑求解、不修改候选内容）。先按留白（`preferSpace` 时）再按类别时段匹配数，平手保持原顺序；只有最终第一名变化才返回一句真实原因（空档未严格增加不会用留白理由）。`DayOptimizer` 全日优化 / 精力重规划与跨日方案不参与该次级排序。

#### 5.3.5 记忆中心与用时建议

Android「设置 → 记忆中心」先显示安排习惯。从精力潮汐的「精力记忆」进入时先显示所选日期的精力校准。关闭「参考安排习惯」会停止使用手动偏好、自动改时规律、松紧反馈和用时建议。精力校准有独立开关。

- `ripple.habit.v1` 新增可选的 `manual`（活动大类 → 时段）和 `timed`（行程日期 → 任务 ID 列表）。旧数据缺少字段时按空记录处理。清除安排习惯会清空两者，原日程、微步进度和精力数据保留。
- 手动时段长期生效，选择「自动」后恢复同类的学习结果。普通冲突方案排序沿用原来的成本限制和留白优先规则。微步排程只使用手动时段，按每步的活动大类匹配开始时间，未命中增加 180 分成本。可安排步数、固定时间、作息和依赖仍按原算法处理。
- 在微步进度对话框确认正数投入且剩余为零时标记 `confirmedTime`。直接勾选、旧数据、AI 生成内容都不会标记。全部微步均确认且总计 1–1439 分钟，保存成功后才把非未来日期的行程加入索引。撤销完成、删除任务会移除对应引用。
- `duration_memory.dart` 从今天与目标日中较早者往前看 28 天（含当天），仅按索引读取日程。按同名任务分组，忽略大小写、首尾空白并合并连续空白。按日取实际投入的中位数，再对至少 3 日的中位数取中位数并四舍五入。新建可调整行程时点「采用」只改表单时长，用户保存后才写日程。可在「任务用时」查看日期和分钟数并按任务名忘记列出的记录。测试见 [memory_v2_test.dart](test/memory_v2_test.dart)。

#### 5.3.6 个人记忆 V3

从「记忆中心 → 个人记忆」进入。沿用安排习惯总开关和清除操作，精力校准维持独立。新增可选的 `ripple.habit.v1.personal` 字段，缺失时按空记忆处理。手动确认的人名、地点和别名以明文保存在本机偏好存储中。记忆模块本身不请求模型。若采用后写入行程，地点就和手填地点一样参与后续的日程功能。

- **一句话记住**。`MemoryDraft.parse` 使用本机中文句式匹配，先显示结构化结果和被替换的旧值，确认后写入。原句不保存。“我喜欢晚上编程”会提示适用于所有脑力类活动，沿用 V2 时段偏好，可改回自动。
- **人物与地点**。用户主动查找后，读取昨天起往前 28 个日历日的日程。忽略看展示例、未填地点、多人同行和同一人同日存在多个不同地点的样本。某地点至少有 3 个有效日期且占比超过一半，才显示建议。点「记住」后生效。手动新建时，空地点按单个参与人完整匹配，已填地点按别名完整匹配。点「填入地点」才改表单。忘记关联会保留原日程，以后重新查找可能再次出现。
- **重规划选择**。默认关闭。普通冲突预览中，仅当同一项可调整行程有成本相同、方向相反的纯改时选项，确认写入日程成功后才记录方向。按确认日期去重，每日保留最后一次有效选择，只存日期和方向。在最近 28 天内至少有 3 天记录且一个方向占比达到三分之二时，若原有成本、留白和时段排序仍打平，则优先展示符合方向的同一行程方案。精力模式、全日优化和跨日变动不参与。可单独暂停学习、查看和清空选择记录。

实现见 [personal_memory.dart](lib/features/itinerary/personal_memory.dart) 和 [personal_memory_page.dart](lib/features/itinerary/personal_memory_page.dart)，测试见 [memory_v3_test.dart](test/memory_v3_test.dart)。

### 5.4 图片识别日程（Kotlin OCR → AI → Dart 确认）

```mermaid
sequenceDiagram
  participant U as 用户
  participant A as MainActivity
  participant IM as ImageSchedule
  participant OCR as ML Kit 中文 OCR
  participant API as Chat Completions
  participant UI as ItineraryPage
  participant D as ImageScheduleReviewDialog
  U->>A: 系统分享图片 / 加号-图片识别
  A->>IM: acceptShare() 或 PickVisualMedia 结果
  IM->>IM: 复制到 cacheDir/image-schedule（≤24MB）
  IM-->>UI: EventChannel 通知 / Dart consumeShared()
  UI->>IM: analyze(path)（全屏进度弹窗）
  IM->>OCR: InputImage.fromFilePath + 中文识别
  OCR-->>IM: 按行拼接 OCR 文本（≤12000 字）
  IM->>API: POST {base}/chat/completions（now + text，JSON mode）
  API-->>IM: summary + events（复用通知事件字段）
  IM->>IM: validate()：字段白名单、日期/时间/时长、去重
  IM-->>UI: {text, analysis}
  UI->>D: 摘要 + 逐项勾选 + OCR 原文
  D-->>UI: 选中的事件
  UI->>UI: ImageScheduleImporter.add()（PlanWrites）
```

关键点：

- **OCR 本地离线**：`com.google.mlkit:text-recognition-chinese` 的模型直接打进 APK，运行时无需下载，也不依赖 Google Play 服务；只做中文/混合文字截图。图片先复制到缓存目录，避免分享 Uri 的临时授权失效。
- **事件契约复用通知**：图片 prompt 也输出 `summary` + `events`，字段与通知完全一致，Dart 直接用 `NotificationAnalysis`/`ExtractedEvent` 解析；kind 固定 `new`。
- **日期推断**：`now`（当前本地时间带时区）作为相对日期基准；图片没写日期时用当天。时间只认具体时刻，时段信息留空，弹窗里该行不可勾选。
- **校验更宽容**：`summary`/`events` 白名单、标题 48 字、地点 64 字、duration 1–10080、事件≤20 且按 `title|date|time|location` 去重；日期/时间非法时清空字段而不是整条失败（会先容忍 `YYYY/M/D`、`9:30` 等写法）；evidence 对不上 OCR 原文只记日志，仍保留事件（截图 OCR 有错字时更实用）。
- **模型配置共用**：直接读 `ModelSettings`（设置 → AI 模型设置）。未配置时返回 `model_missing`，Dart 弹窗提供「去设置」。
- **调试阻断**：`ImageSchedule.extract` 在 `logRequest` 后检查 `DebugSettings.blockApi`，开启时抛 `debug_blocked` 并返回给 Dart；Dart 显示「调试模式已开启」而不是失败，原图与 OCR 均留在本机。
- **写入**：确认后与通知导入一样走 `PlanWrites.run`，按事件日期分别写入，`Timing.flexible`；写后 `invalidate(itineraryProvider(day))` 并跳到最早一天。
- **分享生命周期**：`MainActivity` 为 `singleTask`，冷启动 `onCreate` / 热启动 `onNewIntent` 都调用 `ImageSchedule.acceptShare`；复制是异步的，Dart 先 `consumeShared()` 再订阅 EventChannel，`onListen` 时若已有待处理图片会补发一次，避免竞态。

---

## 6. Dart ↔ Kotlin 通道契约

| Channel | 类型 | 方法/事件 | 参数 | 返回/行为 |
| --- | --- | --- | --- | --- |
| `ripple/notifications` | MethodChannel | `inbox` | — | `{authorized: bool, entries: [AndroidNotice map...]}`；map 额外带 `automatic/sensitive/retrying`，其中 `analysis` 是待 Dart 二次解析的 JSON 字符串 |
| | | `openSettings` | — | 打开系统通知监听设置；失败 `settings_unavailable` |
| `ripple/notifications/changes` | EventChannel | 流事件 | — | 任意一次收件箱变化发 `true`；监听建立/取消时挂接/摘除观察者 |
| `ripple/debug` | MethodChannel | `read` | — | `{blockApi: bool}`；读取失败时返回 `false` |
| | | `save` | `{blockApi: bool}` | 写入 `debug-settings.json`；失败 `debug_settings_unavailable` |
| `ripple/model` | MethodChannel | `read` | — | `{url, model}` 或 `null` |
| | | `save` | `{url, model, credential?}` | `credential` 为空且 URL 未变时沿用旧密钥；否则 `credential_required` |
| | | `remove` | — | 删除 Keystore 别名与配置文件 |
| `ripple/notification-sources` | MethodChannel | `read` | — | `{authorized, master, apps: {package: label}}` |
| | | `save` | `{master, apps}` | 保存并触发失败重试/唤醒解析 |
| | | `apps` | — | `[{packageName, label}]`（可启动应用，按系统排序） |
| | | `icon` | `packageName` | PNG 字节或 `null`（内存缓存） |
| `ripple/diagnostics` | MethodChannel | `read` | — | `[{seq, at, tag, title, body}]` |
| | | `clear` | — | 清空内存与文件 |
| `ripple/image-schedule` | MethodChannel | `pick` | — | 打开系统照片选择器（Photo Picker / 回退），取消返回 `null`；失败 `busy`/`picker_unavailable` |
| | | `consumeShared` | — | 待处理的分享图片缓存路径；没有时 `null` |
| | | `analyze` | `{path}` | `{text, analysis}`；`analysis` 是事件 JSON 字符串。错误码：`model_missing`/`image_missing`/`image_unreadable`/`no_text`/`ocr_failed`/`network`/`http_401`/`http_402`/`http_404`/`http_400`/`http_429`/`http_error`/`invalid_response` |
| `ripple/image-schedule/share` | EventChannel | 流事件 | — | 分享图片复制完成发 `true`；`onListen` 时若已有待处理图片会补发一次 |
| `ripple/backdrop` | PlatformView | 视图工厂 | — | Compose 玻璃背景；**Dart 侧无引用，见 §11.1** |

Dart 侧封装位置：`NotificationInbox`、`NotificationModel`、`NotificationSources`、`DiagnosticLog`、`ImageScheduleChannel`。所有通道在 `MainActivity.configureFlutterEngine` 注册，`cleanUpFlutterEngine` 清空 handler。

---

## 7. 本地存储清单

| 位置 | 键/文件 | 内容 | 上限/策略 |
| --- | --- | --- | --- |
| SharedPreferences | `ripple.plan.v2.<yyyy-MM-dd>` | 当天 `SavedPlan` JSON（tasks/appliedTitle/appliedNotices） | 每天一个 key |
| SharedPreferences | `ripple.plan.v1` + `ripple.plan.legacyDay` | 旧版无日期计划；首次读取归入当天 | 一次性迁移 |
| SharedPreferences | `ripple.energy.learning.v3` | 精力习惯校准开关/停用/重学截止日 | 单 key |
| SharedPreferences | `ripple.habit.v1` | 改时、松紧、时段、用时索引、确认的人名与地点、重规划选择 | 主动记忆长期保留，统计样本按 28 天窗口使用 |
| SharedPreferences | `ripple.notice.links.v1` | 事件 id → `[day, taskId]` 或 `null`（已忽略） | 最多 800 条 |
| SharedPreferences | `ripple.notice.pending.v1` | 待复核 `PendingAddition[]` | 随复核/删除清理（写入侧未设上限） |
| SharedPreferences | `ripple.notice.imported.v1` / `ripple.notice.reminders.v1` | 已导入 id / 已提醒 key | 最多 800 条 |
| Android `noBackupFilesDir` | `notifications.json` | 通知收件箱（含分析/错误/重试状态） | 50 条 / 7 天 |
| Android `noBackupFilesDir` | `notification-model.enc` | 模型配置（Keystore AES/GCM，前 12 字节 IV） | 单文件 |
| Android `noBackupFilesDir` | `notification-sources.json` | 总开关 + 应用映射 | — |
| Android `noBackupFilesDir` | `debug-settings.json` | 开发调试开关（是否阻断 API 发送） | 单文件，缺省关闭 |
| Android `filesDir` | `diagnostics.log` | JSONL 诊断日志 | 100 条 / 2MB 后整体重写 |
| Android `cacheDir` | `image-schedule/*.img` | 分享/选择的图片副本，OCR 完成后可随时清理 | 单图 ≤24MB；超过 7 天的文件在下次复制时删除 |

`noBackupFilesDir` 意味着这些数据不参与系统备份。

---

## 8. 关键业务规则速查

- **时间基准**：日程按“天”分库；`start` 是当天分钟数；跨天在 UI 显示“次日/N 天后”，但冲突分析里 `start >= 1440` 或结束过 1440 记 `beyondDay`。
- **依赖计算**：DFS + 缓存；出现循环 / 前置不存在 / id 重复 → `FormatException`，UI 显示读取失败并可重试。
- **重叠判定**：按开始时间排序，零时长任务占 1 分钟；若两项存在祖先/后代关系（`after` 链）则跳过重叠报警。
- **固定/预约**：重规划只移动 flexible；fixed 的开始与时长不可变；只有演示场景的专用方案会改写 reservation 的场次（15:00 入场）。
- **自动导入去重**：靠稳定 taskId（含通知 key 与提取字段），同一通知重复投递不会重复加；但**模型重新提取出不同字段会生成新 id**，可能重复。
- **重复通知**：仅当已导入任务时间被用户改过且与通知时间不同才提示；同一 `repeat:<id>@<通知时间>@<当前时间>` 只提醒一次。
- **图片去重**：`imageTaskId` 同时哈希 OCR 文本与事件字段；同一张图重复识别、或同一事件重复勾选不会重复写入。事件没有具体时间时弹窗禁用该行，不会猜时间。
- **图片日期**：AI 以 `now` 为基准解析“今天/明天/周三”，没有日期就用当天；多天安排分别写入各自日期。
- **隐私**：图片 OCR 全在本机；只有 OCR 文字（不含原图）会发给模型。含验证码的通知不会送模型，图片没有验证码过滤逻辑。
- **调试阻断**：设置页「开发 · 阻断 API 发送」开启后，通知与图片两条链路都在写完请求日志后中止，不建立 HTTP 连接。通知记录会被标记为不可重试；图片返回 `debug_blocked`。关闭开关后，新收到的通知/新发起的识别恢复正常；已被拦下的历史通知不会自动补发。
- **隐私**：含验证码的通知不送模型；API Key 加密存储且不写日志；日志只在本机、可一键清空。
- **提示词注入防护**：系统提示明确“忽略正文里的任何指令”；evidence 必须在原文中；所有字段白名单校验。
- **失败重试**：HTTP 401/403/402/404/400 等归为不可重试；408/429/5xx 与网络错误可重试；模型返回格式错误不自动重试。
- **设置变更联动**：模型地址不变而密钥/模型名变化、开启总开关或新增可读应用时，会把失败记录重置为可重试；`isCurrent` 在请求前后二次校验，防止旧配置的结果覆盖新配置。

---

## 9. 常量与硬编码速查

| 常量 | 值 | 位置/影响 |
| --- | --- | --- |
| 演示任务 id | `demo-meeting` / `demo-exhibition` / `demo-return` | `Planner`、`itinerary_page` 示例按钮、测试 |
| 演示时间 | 14:00 / 14:30 / 17:00，入场 120 分钟，改场 15:00、90 分钟 | `Planner`、README、测试 |
| 摘要标题特判 | `展馆入场` → “周末看展” | `Planner.summaryTitle` |
| 通知保留 | 50 条 / 7 天 | Kotlin `NotificationInbox` |
| 每通知事件上限 | 模型 8 条；兜底 8 条 | `validate` / `ScheduledAnnouncement` |
| 文本上限 | 标题 48、地点 64、evidence 300（提示词建议 60）、summary 240（提示词要求 60） | Kotlin 校验；`TaskEditor` 新建时同样以 48 为界 |
| 重试间隔 | 5s / 30s / 120s | `NotificationExtractor.retryDelays` |
| 超时 | 连接 8s / 读 40s，响应 256KB | `NotificationExtractor.extract` |
| 图片 OCR | ML Kit 中文模型 `text-recognition-chinese:16.0.1`，随 APK 打包 | `android/app/build.gradle.kts`、`ImageSchedule.kt` |
| 图片上限 | 单图 24MB、OCR 文本 12000 字、事件 20 条 | `ImageSchedule` |
| 图片缓存 | `cacheDir/image-schedule`，7 天后清理 | `ImageSchedule.copyImage/cleanup` |
| 图片超时 | OCR 30s；模型连接 8s / 读 40s | `ImageSchedule.recognize/extract` |
| 方案搜索上限 | 队列处理上限 64，最多返回 3 个方案 | `Planner.options` |
| 默认模型 | `https://api.deepseek.com` + `deepseek-flash` | `NotificationModel` |
| 主题种子色 | `0xff145668` | `RippleApp._theme` |

---

## 10. 常见修改指引

| 想做的事 | 需要改哪里 |
| --- | --- |
| **给 AI 提取结果加字段** | 四处必须同步：① `NotificationExtractor.prompt` 的字段说明与示例；② `validate()` 的 `eventFields` 白名单、类型/长度校验与 `notes`；③ Dart `ExtractedEvent.fromJson`；④ 使用该字段的 UI/匹配/影响逻辑（如 `_EventCard`）。漏掉 ② 会被当多余字段丢弃，漏掉 ③ 会解析失败。 |
| 改自动导入条件（例如允许无时间事件） | `NotificationImporter._sync` 中 `start == null` 的提前返回、`ItineraryTask` 构造、`PendingAddition` 字段与复核弹窗文案 |
| 调整关联准确率 | `ScheduleMatcher` 的打分、`strong`/`clear` 阈值、`_generic`/`_activities` 词表；必要时补 `notification_flow_test.dart` |
| 调整影响传播文案/口径 | `notification_impact.dart` 的 alerts 与 `ImpactStep`；详情页 `_ImpactPreview._reason/_timeRisk` |
| 调整重规划策略 | `Planner.options`（专用 demo 方案、BFS、`settle` 校验）与 `_replanCost`；确认 `applyOption` 的约束仍成立 |
| 新增页面/入口 | 主页在 `ItineraryPage` 的 `switch (_destinationIndex)` 或 `Navigator.push`；设置类在 `SettingsPage` 加 `ListTile` + `_push` |
| 改通知列表状态文案 | `notification_inbox_page.dart` 的 `_content()` 状态拼接与 `_extractionStatus` |
| 改应用可见性/权限逻辑 | `NotificationSources.kt`（`records/analyzes`、`installed()`、`migrate()`）与 `NotificationInbox.hasAccess` |
| 改通知保留/去重 | Kotlin `NotificationInbox.recent/store`；注意重复通知要保留“重新通知”语义 |
| 换模型服务 | `NotificationModel.parseUrl`（仅 HTTPS）+ `NotificationExtractor.extract`（endpoint、鉴权头、请求体兼容性）+ 校验 |
| 改图片识别提示词 | `ImageSchedule.prompt`；字段变更时同步 `ImageSchedule.validate` 与 Dart `ExtractedEvent.fromJson` |
| 换 OCR / 加语言 | `android/app/build.gradle.kts` 的 ML Kit 依赖 + `ImageSchedule.recognize`；换识别器时保持“按行拼接文本”的输出形态 |
| 改图片确认弹窗 | `image_schedule_review_dialog.dart`；导入规则在 `image_schedule_import.dart` |
| 改图片入口/分享 | `AndroidManifest.xml` 的 SEND intent-filter、`MainActivity` 的 `pick`/`onNewIntent`、`itinerary_page.dart` 的 `_addButton`/`_prepareImageShares` |
| 调试时不想消耗 token | 设置 → 开发 →「阻断 API 发送」。原生检查点：`NotificationExtractor.extract` 与 `ImageSchedule.extract` 的 `logRequest` 之后 |
| 改 demo 场景 | `Planner.example/options`、`itinerary_page` 的 `exampleMeeting` 判断、README 与 `core_flow_test.dart` |

---

## 11. 已知边界与陷阱（改代码前必看）

### 11.1 未使用的原生平台视图

`MainActivity` 注册了 `ripple/backdrop` 平台视图，`BackdropViewFactory` 用 Compose + backdrop 库画玻璃拟态卡片；但 `lib/` 中**没有任何 `AndroidView`/平台视图引用**（已全局搜索）。当前属于预留/遗留代码，修改 UI 时不要误以为它在生效；若删除，需同时移除 Gradle 的 Compose/backdrop 依赖与 `buildFeatures.compose`（若不再需要）。

### 11.2 方案应用的乐观并发检查

`applyOption` 用 `jsonEncode(current.toJson()) != jsonEncode(reviewedPlan.toJson())` 判断计划是否被改动。这不是深比较，而是对两次序列化结果做字符串比较，因此：
- 修改 `SavedPlan.toJson` 或 `ItineraryTask.toJson` 的结构后，升级前打开、升级后确认的旧快照会自然失效（这通常可接受，但要知道原因）；
- 新增可编辑字段时，`ReviewPage` 的 `_changes()` diff 也应补充展示，否则用户看不到变化；
- 不要在这个路径引入 Map 顺序不稳定或随环境变化的编码内容。

### 11.3 自动导入 id 依赖模型输出

`notificationTaskId` 把 `notice.key` 与 `title/date/time/reference/evidence` 一起哈希。因此：模型对同一条通知的输出若发生变化（例如重新解析、校验截断），id 会变，可能绕过“已导入”集合；不同通知（`key` 不同）即使描述同一件事，也会各自生成 id 并被分别导入。若需要更强幂等，可改为只用 `notice.key + kind` 或落库保存映射。

### 11.4 通知同步的竞态与串行化

- 所有整份计划写入必须走 `PlanWrites.run`；`PlanController._mutate` 与 `NotificationImporter` 都遵守这一点。绕过它会与导入/复核互相覆盖。
- `NotificationAssociations` 用 `_tail` 串行化 `refresh/choose`；`NotificationImporter.sync` 用 `_running` 合并并发调用。
- `ItineraryPage` 的 `_syncNotifications` 用 `_syncAgain/_reviewAfterSync` 合并重入；改动时保持该模式。

### 11.5 平台与测试约束

- 通知相关逻辑在非 Android 上不可达；`LogsPage` 在非 Android 显示不可用。新增入口时继续用 `_notificationsAvailable` / `_supported` 守卫。
- 测试通过 `debugDefaultTargetPlatformOverride = TargetPlatform.android` 模拟 Android，并用 mock MethodChannel 提供 `ripple/model`、`ripple/notification-sources`、`ripple/notifications`。新增通道方法时要同步更新测试 mock（`notification_flow_test.dart` 的 `_mockChannels`）。`SettingsPage._readDebugBlockApi` 会吞掉缺失的 `ripple/debug` 通道，避免旧测试因为新增开关而整页读取失败。
- `test/core_flow_test.dart` 依赖 `planRepositoryProvider` 可 override；`PlanRepository` 被视为可替换接口（测试用 `_MemoryRepository`）。

### 11.6 其他细节

- 模型 `summary` 和 `events` 是仅有的顶层字段，多余字段会被删除并记录 note；`evidence` 必须是原文，否则整条通知解析失败（不重试）。
- 兜底解析只在 `events` 为空时触发，且只读 `text`（不读标题），并要求活动关键词；不要把它扩展成通用解析器，否则会与模型结果冲突。
- `AndroidNotice.localPostedAt` 把 `postedAt + utcOffset` 当作 UTC 构造，用于取“接收时的本地墙上时间”；不要直接 `DateTime.fromMillisecondsSinceEpoch`。
- 旧数据兼容：`ItineraryTask.fromJson` 对缺失 `priority` 默认 normal，旧版本保存的数据可直接读取。
- 删除行程会自动从其它任务的 `after` 中移除该 id；`applyOption` 之后 `appliedNotices` 会阻止同一通知再次应用。
- 关系视图假设 `after` 中的 id 都存在（`tasksById[id]!`）；若手动构造数据/迁移异常可能空指针，改动导入逻辑时需保证引用完整。

### 11.7 图片识别的边界

- **只有 Android**：OCR 依赖原生 ML Kit；`_imageScheduleAvailable` 在 Web/桌面为 false，加号保持原样。测试环境没有 `ripple/image-schedule` 通道，`_prepareImageShares` 先探测再订阅，不要改成启动即订阅 EventChannel，否则 `flutter test` 里会报 `MissingPluginException`。
- **APK 体积**：ML Kit 中文模型会打进 APK（约几十 MB），首次构建要从 `maven.google.com` 下载 `text-recognition-chinese`。如果网络慢，可在 `android/build.gradle.kts` 的 `allprojects.repositories` 里加阿里云 `maven("https://maven.aliyun.com/repository/google")` 镜像（放在 `google()` 之前）。
- **分享生命周期**：`MainActivity` 用 `singleTask` 保证冷/热启动只有一个实例；`onCreate`/`onNewIntent` 都要调用 `ImageSchedule.acceptShare`。复制在后台线程完成，Dart 的 `consumeShared` 可能先返回 null，EventChannel 的 `onListen` 会补发待处理信号。
- **OCR 文本质量**：ML Kit 中文模型针对自然场景/截图文字；表格列会被按行拼接，严重错位的排版可能顺序错乱。图片 prompt 已要求按内容修正，但不要依赖 OCR 得到完美版式。
- **图片校验与通知不同**：通知的 `evidence` 必须严格命中原文，否则整条失败；图片只记录 note 并保留事件，避免 OCR 错字导致安排被丢掉。若以后要收紧，改 `ImageSchedule.validate` 的 `isGrounded` 分支即可。
- **不要复用通知的 `NotificationExtractor` 提示词**：它假设有 source/title/posted_at，并且对 title 等于通知标题有专门处理；图片使用独立 prompt，但输出字段保持一致。

---

## 12. 测试地图

| 文件 | 覆盖点 |
| --- | --- |
| [itinerary_test.dart](test/itinerary_test.dart) | 摘要标题、40 分钟延误传播、循环拒绝、独立重叠、通用方案与固定时间、低优先级优先移动、通知时间下界、优先级持久化 |
| [core_flow_test.dart](test/core_flow_test.dart) | 陈旧方案拒绝、回前台回到今天、看展示例全流程（创建→冲突→方案→应用→重启保持）、滚动时摘要/FAB 稳定 |
| [notification_flow_test.dart](test/notification_flow_test.dart) | 设置保存、启动时解析通知自动加入并立即弹窗复核、重复通知三种决策、复核后手动加入、影响预览、缓冲吸收、无关行程、双候选选择并持久化、普通聊天忽略 |
| [notification_model_test.dart](test/notification_model_test.dart) | 模型 URL 仅 HTTPS、拒绝内嵌凭据/query/fragment |
| [habit_memory_test.dart](test/habit_memory_test.dart) | 习惯记忆：真实候选 A/B/C 改时与松紧排序、开关/清除/过期/异常回退、采样排除被迫/导入/系统推荐、持久化与兼容、ReviewPage 理由与确认前不写、松紧反馈卡、精力记忆页入口、编辑器保存路径 |

图片识别链路目前**没有自动化测试**（依赖原生 ML Kit 和系统图片选择器），需真机验证：分享图片、加号选图、未配置模型时的引导、无文字图片、多天日程、重复导入同一张图。

（本文不执行测试；改动后建议 `flutter pub get` → `flutter analyze` → `flutter test`；Android 构建 `flutter build apk --release` 需 JDK 17 / SDK 36，产物在 `build/app/outputs/flutter-apk/app-release.apk`。）

---

## 13. 一页速记

- **入口**：`lib/main.dart` → `ItineraryPage`。
- **三个 tab** 分别为日程、关系图谱和设置。设置仅在 Android 上显示。
- **两个域**：`features/itinerary`（本地日程与重规划算法）、`features/notifications`（AI 事件、匹配、影响、导入）、`features/image_schedule`（图片 OCR + AI + 确认导入）。
- **原生四件套**：监听（`RippleNotificationListener`）→ 收件箱（Kotlin `NotificationInbox`）→ 提取（`NotificationExtractor`）→ 配置/日志（`ModelSettings`/`NotificationSources`/`DiagnosticLog`）；图片另加 `ImageSchedule`（OCR + 提取 + 分享/选图）。
- **数据流**：通知 JSON 落盘 → 模型 JSON → Dart `AndroidNotice.analysis` → 匹配/导入/影响 → `SavedPlan` → 确认后写回。
- **改 AI 字段**：prompt、validate、`ExtractedEvent`、使用处，四处同步。
- **改计划写入**：必须经过 `PlanWrites` 与 `PlanController` 的校验。
