import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../collaboration/connections_page.dart';
import '../collaboration/meeting_alerts.dart';
import '../image_schedule/image_schedule_channel.dart';
import '../image_schedule/image_schedule_flow.dart';
import '../notifications/notification_association.dart';
import '../notifications/notification_import.dart';
import '../notifications/notification_inbox.dart';
import '../notifications/notification_inbox_page.dart';
import '../notifications/notification_review_dialog.dart';
import '../settings/settings_page.dart';
import 'day_picker.dart';
import 'energy_card.dart';
import 'habit_feedback.dart';
import 'itinerary.dart';
import 'micro_steps_page.dart';
import 'micro_review.dart';
import 'plan_controller.dart';
import 'relationship_view.dart';
import 'review_page.dart';
import 'task_editor.dart';

class ItineraryPage extends ConsumerStatefulWidget {
  const ItineraryPage({super.key});

  @override
  ConsumerState<ItineraryPage> createState() => _ItineraryPageState();
}

class _ItineraryPageState extends ConsumerState<ItineraryPage> {
  bool _working = false;
  bool _scrolling = false;
  int _destinationIndex = 0;
  DateTime _day = planDay(DateTime.now());
  late final AppLifecycleListener _appLifecycle;
  StreamSubscription<dynamic>? _notificationChanges;
  bool _syncingNotifications = false;
  bool _syncAgain = false;
  bool _reviewAfterSync = false;
  bool _reviewingNotifications = false;
  StreamSubscription<dynamic>? _imageShares;
  bool _imageChannelReady = false;
  bool _preparingImageShares = false;
  bool _imageBusy = false;
  bool _imageAgain = false;
  bool _addMenuOpen = false;
  static const _textChannel = MethodChannel('ripple/event-text');
  bool _takingText = false;

  bool get _notificationsAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  bool get _imageScheduleAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _appLifecycle = AppLifecycleListener(
      onShow: _returnToToday,
      onResume: _onResume,
    );
    if (_notificationsAvailable) {
      _textChannel.setMethodCallHandler((_) async => _takeSharedText());
      WidgetsBinding.instance.addPostFrameCallback((_) => _takeSharedText());
      _notificationChanges = NotificationInbox.changes.listen(
        (_) => _syncNotifications(),
        onError: (Object _) => _syncNotifications(),
      );
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _syncNotifications(review: true),
      );
    }
    if (_imageScheduleAvailable) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _prepareImageShares(),
      );
    }
  }

  @override
  void dispose() {
    if (_notificationsAvailable) _textChannel.setMethodCallHandler(null);
    _notificationChanges?.cancel();
    _imageShares?.cancel();
    _appLifecycle.dispose();
    super.dispose();
  }

  void _onResume() {
    unawaited(_syncNotifications(review: true));
    if (_imageChannelReady) {
      unawaited(_takeSharedImage());
    } else {
      unawaited(_prepareImageShares());
    }
  }

  void _returnToToday() {
    final today = planDay(DateTime.now());
    if (_day == today) return;
    setState(() {
      _day = today;
      _scrolling = false;
      _addMenuOpen = false;
    });
  }

  Future<void> _syncNotifications({bool review = false}) async {
    if (!mounted || !_notificationsAvailable) return;
    if (_syncingNotifications) {
      _syncAgain = true;
      _reviewAfterSync |= review;
      return;
    }
    _syncingNotifications = true;
    var reminders = 0;
    try {
      final inbox = await NotificationInbox.read();
      if (!mounted) return;
      try {
        final importer = ref.read(notificationImporterProvider);
        reminders = (await importer.sync(inbox: inbox)).reminders;
      } catch (_) {
        // 写入失败时，下次同步重试。
      }
      if (!mounted) return;
      final alerts = await ref
          .read(notificationAssociationsProvider.notifier)
          .refresh(inbox);
      if (alerts > 0 && mounted && ModalRoute.of(context)?.isCurrent == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('$alerts 条通知需要核对关联行程'),
            action: SnackBarAction(
              label: '查看关联',
              onPressed: _openAssociationInbox,
            ),
          ),
        );
      }
    } catch (_) {
      // 保留上次结果，等待下一次同步。
    } finally {
      _syncingNotifications = false;
      if (_syncAgain && mounted) {
        final review = _reviewAfterSync;
        _syncAgain = false;
        _reviewAfterSync = false;
        unawaited(_syncNotifications(review: review));
      }
    }
    if ((review || reminders > 0) && mounted) {
      try {
        await _reviewImports();
      } catch (_) {
        // 保留待确认项目，等待下一次打开。
      }
    }
  }

  /// Asks once per app start which automatic additions should stay.
  Future<void> _reviewImports() async {
    if (_reviewingNotifications || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    final importer = ref.read(notificationImporterProvider);
    final pending = await importer.pending();
    if (pending.isEmpty || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (_reviewingNotifications) return;
    _reviewingNotifications = true;
    try {
      final decisions = await showDialog<Map<String, ImportDecision>>(
        context: context,
        builder: (_) => NotificationReviewDialog(items: pending),
      );
      if (decisions == null) return;
      await importer.resolve(pending, decisions);
    } finally {
      _reviewingNotifications = false;
    }
  }

  /// Checks that the native image channel exists, then listens for shares.
  /// Trying the method channel first also keeps environments without the
  /// channel (tests, other platforms) from opening an EventChannel.
  Future<void> _prepareImageShares() async {
    if (!mounted ||
        !_imageScheduleAvailable ||
        _imageChannelReady ||
        _preparingImageShares) {
      return;
    }
    _preparingImageShares = true;
    try {
      final path = await ImageScheduleChannel.consumeShared();
      if (!mounted) return;
      _imageShares = ImageScheduleChannel.shares.listen(
        (_) => _takeSharedImage(),
        onError: (Object _) => _takeSharedImage(),
      );
      _imageChannelReady = true;
      if (path != null) await _startImageSchedule(path: path);
    } on ImageScheduleFailure {
      // 原生通道不可用（例如测试环境），静默跳过分享入口。
    } catch (_) {
      // 初始化失败时不影响主页，下次回前台再试。
    } finally {
      _preparingImageShares = false;
    }
  }

  /// Takes a share that was copied by the native side and starts parsing it.
  Future<void> _takeSharedImage() async {
    if (!mounted || !_imageScheduleAvailable || !_imageChannelReady) return;
    if (_imageBusy) {
      _imageAgain = true;
      return;
    }
    String? path;
    try {
      path = await ImageScheduleChannel.consumeShared();
    } on ImageScheduleFailure {
      return;
    }
    if (path == null || !mounted) return;
    await _startImageSchedule(path: path);
  }

  Future<void> _startImageSchedule({String? path}) async {
    if (!mounted) return;
    if (_imageBusy) {
      _imageAgain = true;
      return;
    }
    _imageBusy = true;
    _closeAddMenu();
    try {
      final day = await startImageScheduleFlow(context, ref, path: path);
      if (day != null && mounted) {
        _viewPlan(day);
        unawaited(_syncNotifications());
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('图片识别失败，请重试。')));
      }
    } finally {
      _imageBusy = false;
      if (_imageAgain) {
        _imageAgain = false;
        unawaited(_takeSharedImage());
      }
    }
  }

  Future<void> _takeSharedText() async {
    if (_takingText || !mounted) return;
    _takingText = true;
    try {
      while (mounted) {
        final text = await _textChannel.invokeMethod<String>('take');
        if (text == null || !mounted) return;
        await _addFromText(text);
      }
    } on MissingPluginException {
      // Older hosts do not support text sharing.
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('读取分享文本失败，请重新分享。')));
      }
    } finally {
      _takingText = false;
    }
  }

  Future<void> _addFromText(String text) async {
    final saved = await Navigator.of(context).push<DateTime>(
      MaterialPageRoute(
        builder: (_) =>
            TaskEditor(day: planDay(DateTime.now()), initialText: text),
      ),
    );
    if (saved != null) unawaited(_syncNotifications());
  }

  void _closeAddMenu() {
    if (!_addMenuOpen) return;
    setState(() => _addMenuOpen = false);
  }

  Future<void> _change(Future<void> Function(PlanController) operation) async {
    setState(() => _working = true);
    try {
      await operation(ref.read(itineraryProvider(_day).notifier));
      unawaited(_syncNotifications());
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is FormatException ? error.message : '保存失败，请重试。',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _edit([ItineraryTask? task]) async {
    final day = _day;
    final saved = await Navigator.of(context).push<DateTime>(
      MaterialPageRoute(
        builder: (_) => TaskEditor(day: day, task: task),
      ),
    );
    if (saved != null) unawaited(_syncNotifications());
  }

  void _viewPlan(DateTime day) {
    setState(() {
      _day = planDay(day);
      _destinationIndex = 0;
      _scrolling = false;
      _addMenuOpen = false;
    });
  }

  void _openAssociationInbox() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => NotificationInboxPage(
          onViewPlan: _viewPlan,
          associationsFirst: true,
        ),
      ),
    );
  }

  void _review(
    SavedPlan plan,
    PlanAnalysis analysis, {
    bool energyOnly = false,
  }) {
    final day = _day;
    final now = DateTime.now();
    final from = day == planDay(now) ? now.hour * 60 + now.minute : 0;
    Navigator.of(context).push<bool>(
      MaterialPageRoute(
        builder: (_) => ReviewPage(
          day: day,
          plan: plan,
          analysis: analysis,
          options: energyOnly
              ? const []
              : PlanController.planner.options(
                  plan.tasks,
                  analysis,
                  from: from,
                ),
          energyOnly: energyOnly,
          // The demo delay is already in the saved plan. Do not undo it.
          minimumStarts: {
            for (final task in plan.tasks)
              if (task.id == Planner.demoMeeting && task.start == 14 * 60 + 40)
                task.id: task.start,
          },
        ),
      ),
    );
  }

  bool _handleScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification &&
        (!_scrolling || _addMenuOpen)) {
      setState(() {
        _scrolling = true;
        _addMenuOpen = false;
      });
    }
    if (notification is ScrollEndNotification && _scrolling) {
      setState(() => _scrolling = false);
    }
    return false;
  }

  void _selectDestination(int index) {
    if (index == _destinationIndex) return;
    setState(() {
      _destinationIndex = index;
      _scrolling = false;
      _addMenuOpen = false;
    });
  }

  // Keep the layout stable while the add button is out of sight.
  Widget _duringRest(Widget child) => Visibility(
    visible: !_scrolling,
    maintainState: true,
    maintainAnimation: true,
    maintainSize: true,
    child: child,
  );

  /// Android also accepts local event text and images.
  Widget _addButton() {
    if (!_imageScheduleAvailable) {
      return FloatingActionButton(
        heroTag: 'ripple-add',
        tooltip: '添加行程',
        onPressed: _working ? null : _edit,
        child: const Icon(Icons.add),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (_addMenuOpen) ...[
          _addMenuItem(
            label: '图片识别日程',
            icon: Icons.image_search,
            onPressed: _working
                ? null
                : () {
                    _closeAddMenu();
                    unawaited(_startImageSchedule());
                  },
          ),
          const SizedBox(height: 12),
          _addMenuItem(
            label: '添加行程',
            icon: Icons.edit_note,
            onPressed: _working
                ? null
                : () {
                    _closeAddMenu();
                    _edit();
                  },
          ),
          const SizedBox(height: 12),
        ],
        FloatingActionButton(
          heroTag: 'ripple-add',
          tooltip: _addMenuOpen ? '关闭添加菜单' : '添加行程',
          onPressed: _working
              ? null
              : () => setState(() => _addMenuOpen = !_addMenuOpen),
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 150),
            child: Icon(
              _addMenuOpen ? Icons.close : Icons.add,
              key: ValueKey(_addMenuOpen),
            ),
          ),
        ),
      ],
    );
  }

  Widget _addMenuItem({
    required String label,
    required IconData icon,
    required VoidCallback? onPressed,
  }) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Card(
        margin: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(label, style: Theme.of(context).textTheme.labelLarge),
          ),
        ),
      ),
      const SizedBox(width: 10),
      FloatingActionButton.small(
        heroTag: 'ripple-add-$label',
        tooltip: label,
        onPressed: onPressed,
        child: Icon(icon),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: Theme.of(context).brightness == Brightness.dark
        ? SystemUiOverlayStyle.light
        : SystemUiOverlayStyle.dark,
    child: ref
        .watch(itineraryProvider(_day))
        .when(
          loading: () => const Scaffold(
            body: Center(
              child: CircularProgressIndicator(semanticsLabel: '正在读取行程'),
            ),
          ),
          error: (_, _) => Scaffold(
            body: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('行程读取失败。'),
                  TextButton(
                    onPressed: () => ref.invalidate(itineraryProvider(_day)),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
          data: _content,
        ),
  );

  Widget _content(SavedPlan plan) {
    final isSchedule = _destinationIndex == 0;
    final associationAlerts = _notificationsAvailable
        ? ref.watch(
            notificationAssociationsProvider.select(
              (links) =>
                  links.values.where((link) => link.needsAttention).length,
            ),
          )
        : 0;
    final sideInset =
        (MediaQuery.sizeOf(context).width - 640).clamp(0.0, double.infinity) /
            2 +
        16;
    return PopScope(
      canPop: isSchedule && !_addMenuOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_addMenuOpen) {
          _closeAddMenu();
          return;
        }
        _selectDestination(0);
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 48,
          actions: [
            if (_notificationsAvailable)
              MeetingAlerts(plan: plan, tab: _destinationIndex),
            if (associationAlerts > 0 && _destinationIndex != 3)
              IconButton(
                tooltip: '查看通知关联',
                onPressed: _openAssociationInbox,
                icon: Badge.count(
                  count: associationAlerts,
                  child: const Icon(Icons.notifications_outlined),
                ),
              ),
          ],
          title: _destinationIndex >= 2
              ? Text(_destinationIndex == 2 ? '协同' : '设置')
              : TextButton.icon(
                  onPressed: _working
                      ? null
                      : () async {
                          _closeAddMenu();
                          final selected = await pickPlanDay(context, _day);
                          if (mounted && selected != null) {
                            setState(() => _day = selected);
                          }
                        },
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: Text(planDayLabel(_day)),
                ),
        ),
        floatingActionButton: isSchedule
            ? _duringRest(
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _addButton(),
                ),
              )
            : null,
        bottomNavigationBar: NavigationBar(
          selectedIndex: _destinationIndex,
          onDestinationSelected: _selectDestination,
          destinations: [
            const NavigationDestination(
              icon: Icon(Icons.calendar_today_outlined),
              selectedIcon: Icon(Icons.calendar_today),
              label: '日程',
            ),
            const NavigationDestination(
              icon: Icon(Icons.account_tree_outlined),
              selectedIcon: Icon(Icons.account_tree),
              label: '关系',
            ),
            if (_notificationsAvailable)
              const NavigationDestination(
                icon: Icon(Icons.people_outline),
                selectedIcon: Icon(Icons.people),
                label: '协同',
              ),
            if (_notificationsAvailable)
              const NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: '设置',
              ),
          ],
        ),
        body: Stack(
          children: [
            Positioned.fill(
              child: SafeArea(
                bottom: false,
                child: switch (_destinationIndex) {
                  0 => _schedule(
                    plan,
                    PlanController.planner.analyze(plan.tasks),
                    sideInset,
                  ),
                  1 => _relationships(plan, sideInset),
                  2 => const ConnectionsPage(),
                  _ => SettingsPage(onViewPlan: _viewPlan),
                },
              ),
            ),
            if (_addMenuOpen)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _closeAddMenu,
                  child: const ColoredBox(color: Color(0x1A000000)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  void _openMicroSteps(ItineraryTask task, {DateTime? source}) {
    final day = source ?? _day;
    Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => MicroStepsPage(day: day, task: task)),
    );
  }

  Widget _schedule(SavedPlan plan, PlanAnalysis analysis, double sideInset) {
    final theme = Theme.of(context);
    final previous = adjacentDay(_day, -1);
    final prior = ref.watch(itineraryProvider(previous)).asData?.value;
    final incoming = carriedSteps(prior?.tasks ?? const []);
    if (plan.tasks.isEmpty && incoming.isEmpty) return _empty(sideInset);
    final summaryTitle = PlanController.planner.summaryTitle(plan.tasks) ?? '昨日续排';

    final tasks = [...plan.tasks]
      ..sort((a, b) {
        final byTime = a.start.compareTo(b.start);
        return byTime != 0 ? byTime : a.id.compareTo(b.id);
      });
    final scheduled = [
      for (final task in tasks)
        for (final step in task.steps)
          if (step.start != null && !step.tomorrow)
            (task: task, step: step, source: _day, conflict: false),
      for (final item in incoming)
        (task: item.owner, step: item.step.at(item.start), source: previous,
          conflict: item.conflicts(tasks)),
    ]..sort((a,b) => a.step.start!.compareTo(b.step.start!));
    final headerCount = scheduled.isEmpty ? 1 : 2;
    final impacts = <String, List<TaskConflict>>{};
    for (final conflict in analysis.conflicts) {
      (impacts[conflict.task.id] ??= []).add(conflict);
    }
    final hasExample = tasks.any((task) => task.id == Planner.demoExhibition);
    final exampleMeeting = tasks
        .where(
          (task) => task.id == Planner.demoMeeting && task.start == 14 * 60,
        )
        .firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(sideInset, 12, sideInset, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Card.filled(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Row(
                          children: [
                            Expanded(
                              child: Semantics(
                                header: true,
                                child: Text(
                                  summaryTitle,
                                  style: theme.textTheme.titleLarge,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${tasks.length} 项行程',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (impacts.isNotEmpty) ...[
                        const Divider(height: 1),
                        Row(
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 19,
                              color: theme.colorScheme.error,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '${impacts.length} 项行程有时间冲突',
                                style: theme.textTheme.bodyMedium,
                              ),
                            ),
                            TextButton(
                              onPressed: _working
                                  ? null
                                  : () => _review(plan, analysis),
                              child: const Text('查看冲突'),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (plan.appliedTitle != null)
                Semantics(
                  liveRegion: true,
                  child: Card.filled(
                    child: ListTile(
                      leading: const Icon(Icons.check_circle_outline),
                      title: Text('已应用方案：${plan.appliedTitle}'),
                    ),
                  ),
                ),
              if (exampleMeeting != null &&
                  hasExample &&
                  plan.appliedTitle == null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: const Text('模拟朋友晚到 40 分钟'),
                    onPressed: _working
                        ? null
                        : () => _change(
                            (controller) => controller.saveTask(
                              exampleMeeting.reschedule(start: 14 * 60 + 40),
                            ),
                          ),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: NotificationListener<ScrollNotification>(
            onNotification: _handleScroll,
            child: ListView.builder(
              key: const PageStorageKey('itinerary-timeline'),
              padding: EdgeInsets.fromLTRB(sideInset, 0, sideInset, 88),
              itemCount: tasks.length + headerCount + 1,
              itemBuilder: (_, row) {
                if (row == 0) {
                  return EnergyCard(
                    key: ValueKey(_day),
                    day: _day,
                    tasks: [...tasks, for (final item in incoming) item.block],
                    onPlan: tasks.isEmpty ? null : () => _review(plan, analysis, energyOnly: true),
                  );
                }
                if (row == 1 && scheduled.isNotEmpty) {
                  final first = scheduled.first.step;
                  final conflict = scheduled.any((entry) => entry.conflict);
                  return ExpansionTile(
                    key: PageStorageKey('micro-${planDayKey(_day)}'),
                    leading: conflict ? Icon(Icons.warning_amber_rounded, color: theme.colorScheme.error)
                        : const Icon(Icons.checklist_rounded),
                    title: Text('微步安排 · ${scheduled.length} 步'),
                    initiallyExpanded: tasks.isEmpty,
                    subtitle: Text(conflict ? '续排时间有冲突，点开重新安排' : '${first.timeLabel}  ${first.title}',
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                    children: [
                      for (final entry in scheduled)
                        ListTile(
                          title: Text(entry.step.title),
                          subtitle: Text('${entry.source == previous ? '昨日续排 · ' : ''}${entry.step.timeLabel} · ${entry.task.title}${entry.conflict ? ' · 时间冲突' : ''}'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _working ? null : () => _openMicroSteps(entry.task, source: entry.source),
                        ),
                    ],
                  );
                }
                if (row == tasks.length + headerCount) {
                  if (_day.isAfter(planDay(DateTime.now()))) {
                    return const SizedBox.shrink();
                  }
                  return Padding(
                    padding: const EdgeInsets.only(top: 18),
                    child: DayTightnessCard(day: _day),
                  );
                }
                final index = row - headerCount;
                final task = tasks[index];
                return _TimelineRow(
                  task: task,
                  conflicts: impacts[task.id] ?? const [],
                  first: index == 0,
                  last: index == tasks.length - 1,
                  onPressed: _working ? null : () => _edit(task),
                  onSteps: _working ? null : () => _openMicroSteps(task),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Widget _relationships(SavedPlan plan, double sideInset) {
    if (plan.tasks.isEmpty) return _empty(sideInset);
    final day = _day;
    return RelationshipView(
      key: ValueKey(_day),
      day: _day,
      plan: plan,
      onEdit: _edit,
      onAdd: () => _edit(),
      onEvents: _notificationsAvailable
          ? (task) {
              Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) => NotificationInboxPage(
                    relatedTask: (day: day, taskId: task.id),
                    onViewPlan: _viewPlan,
                  ),
                ),
              );
            }
          : null,
      onReview: (analysis) => _review(plan, analysis),
      onChanged: () => unawaited(_syncNotifications()),
    );
  }

  Widget _empty(double sideInset) {
    final theme = Theme.of(context);
    return CustomScrollView(
      slivers: [
        if (_destinationIndex == 0)
          SliverPadding(
            padding: EdgeInsets.fromLTRB(sideInset, 12, sideInset, 0),
            sliver: SliverToBoxAdapter(
              child: EnergyCard(
                key: ValueKey(_day),
                day: _day,
                tasks: const [],
              ),
            ),
          ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(sideInset, 24, sideInset, 80),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.event_available_outlined,
                  size: 48,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(height: 16),
                Text('这一天还没有安排', style: theme.textTheme.titleLarge),
                const SizedBox(height: 8),
                Text(
                  _destinationIndex == 1
                      ? '添加行程，或用看展示例体验前置关系和延误试算。'
                      : '点右下角添加行程，或先试试看展示例。',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 16),
                if (_destinationIndex == 1)
                  FilledButton.icon(
                    onPressed: _working ? null : () => _edit(),
                    icon: const Icon(Icons.add),
                    label: const Text('添加行程'),
                  ),
                OutlinedButton(
                  onPressed: _working
                      ? null
                      : () => _change((controller) => controller.addExample()),
                  child: const Text('创建看展示例'),
                ),
                if (_destinationIndex == 0 &&
                    !_day.isBefore(planDay(DateTime.now())))
                  TextButton.icon(
                    icon: const Icon(Icons.waves_rounded),
                    onPressed: _working
                        ? null
                        : () => _change(
                            (controller) => controller.addEnergyExample(),
                          ),
                    label: const Text('创建精力示例'),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.onSteps,
    required this.task,
    required this.conflicts,
    required this.first,
    required this.last,
    required this.onPressed,
  });

  final ItineraryTask task;
  final List<TaskConflict> conflicts;
  final bool first;
  final bool last;
  final VoidCallback? onPressed;
  final VoidCallback? onSteps;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final detail = [
      if (task.location.isNotEmpty) task.location,
      if (task.duration > 0) '${task.duration} 分钟',
      if (task.timing != Timing.flexible) task.timing.label,
      if (task.steps.isNotEmpty)
        '微步 ${task.steps.completed}/${task.steps.length}',
      if (task.steps.any((s) => s.tomorrow))
        '次日续排 ${task.steps.where((s) => s.tomorrow).length} 步',
      if (task.steps.any((s) => s.displaced)) '微步需重排',
    ].join('　');
    return CustomPaint(
      painter: _TrackPainter(
        first: first,
        last: last,
        line: scheme.outlineVariant,
        node: conflicts.isEmpty ? scheme.primary : scheme.error,
      ),
      child: Padding(
        padding: const EdgeInsets.only(left: 12),
        child: ListTile(
          onTap: onPressed,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 4,
          ),
          trailing: IconButton(
            tooltip: '微步拆解',
            icon: Icon(
              task.steps.isNotEmpty && task.steps.completed == task.steps.length
                  ? Icons.task_alt
                  : Icons.checklist_rounded,
              color: task.steps.isEmpty ? scheme.onSurfaceVariant : scheme.primary,
            ),
            onPressed: onSteps,
          ),
          title: Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                clockTime(task.start),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              Text(task.title),
            ],
          ),
          subtitle: detail.isEmpty && conflicts.isEmpty
              ? null
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (detail.isNotEmpty) Text(detail),
                    for (final conflict in conflicts)
                      Text(
                        conflict.summary,
                        style: TextStyle(color: scheme.error),
                      ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _TrackPainter extends CustomPainter {
  const _TrackPainter({
    required this.first,
    required this.last,
    required this.line,
    required this.node,
  });

  final bool first;
  final bool last;
  final Color line;
  final Color node;

  @override
  void paint(Canvas canvas, Size size) {
    const center = Offset(7, 28);
    canvas.drawLine(
      Offset(center.dx, first ? center.dy : 0),
      Offset(center.dx, last ? center.dy : size.height),
      Paint()
        ..color = line
        ..strokeWidth = 1.5,
    );
    canvas.drawCircle(center, 4, Paint()..color = node);
  }

  @override
  bool shouldRepaint(covariant _TrackPainter oldDelegate) =>
      first != oldDelegate.first ||
      last != oldDelegate.last ||
      line != oldDelegate.line ||
      node != oldDelegate.node;
}
