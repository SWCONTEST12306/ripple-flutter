import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../itinerary/energy_store.dart';
import '../itinerary/plan_controller.dart';
import 'connection_api.dart';
import 'connections_page.dart';
import 'meeting_impact.dart';
import 'meeting_page.dart';

/// Only active while one of the main tabs is visible. No local event data
/// goes into the agenda request, including on notification-driven refresh.
class MeetingAlerts extends ConsumerStatefulWidget {
  const MeetingAlerts({
    super.key,
    required this.plan,
    required this.tab,
    this.store = const IdentityStore(),
    this.api = const ConnectionApi(),
  });
  final SavedPlan plan;
  final int tab;
  final IdentityStore store;
  final ConnectionApi api;
  @override
  ConsumerState<MeetingAlerts> createState() => _MeetingAlertsState();
}

class _MeetingAlertsState extends ConsumerState<MeetingAlerts> {
  Identity? _me;
  List<MeetingImpact> _items = [];
  bool _reading = false, _pending = false, _active = true;
  late final Timer _timer;
  late final AppLifecycleListener _life;

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(
      onPause: () => _active = false,
      onResume: () {
        _active = true;
        _sync();
      },
    );
    _timer = Timer.periodic(const Duration(seconds: 8), (_) => _sync());
    WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
  }

  @override
  void didUpdateWidget(MeetingAlerts old) {
    super.didUpdateWidget(old);
    if (old.plan != widget.plan || old.tab != widget.tab) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _sync());
    }
  }

  @override
  void dispose() {
    _timer.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _sync() async {
    if (!mounted || !_active || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (_reading) {
      _pending = true;
      return;
    }
    _reading = true;
    try {
      final me = await widget.store.read();
      if (!mounted) return;
      if (_me?.id != me?.id || _me?.server.address != me?.server.address) {
        setState(() {
          _me = me;
          _items = [];
        });
      }
      if (me == null) return;
      final data = await widget.api.call(me, 'teams', {'op': 'agenda'});
      if (!mounted) return;
      final agenda = (data['agenda'] as List).cast<Json>();
      final result = <MeetingImpact>[];
      if (agenda.isNotEmpty) {
        final repo = ref.read(planRepositoryProvider);
        final cache = <DateTime, Future<SavedPlan>>{};
        Future<SavedPlan> load(DateTime day) =>
            cache.putIfAbsent(day, () => repo.load(day));
        final profile = await ref.read(energyProfileProvider.future);
        final now = DateTime.now().millisecondsSinceEpoch ~/ 60000;
        for (final row in agenda) {
          try {
            final issue = await MeetingImpact.detect(row, load, profile, now);
            if (issue != null) result.add(issue);
          } on FormatException catch (e) {
            result.add(MeetingImpact(row, '请检查本机日程', e.message));
          }
        }
      }
      if (mounted && (_items.isNotEmpty || result.isNotEmpty)) {
        setState(() => _items = result);
      }
    } catch (e) {
      if (mounted && e is ConnectionFailure && e.invalidSession) {
        setState(() => _items = []);
      }
      // Retain the last local warning through short network outages.
    } finally {
      _reading = false;
      if (_pending) {
        _pending = false;
        _sync();
      }
    }
  }

  Future<void> _show() async {
    final me = _me;
    if (me == null) return;
    final selected = await showModalBottomSheet<MeetingImpact>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      builder: (ctx) => FractionallySizedBox(
        heightFactor: .7,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('团队日程变化', style: Theme.of(ctx).textTheme.titleLarge),
            const Text('冲突详情仅在本机显示。点开任务查看或发起改期。'),
            for (final item in _items)
              Card.outlined(
                child: ListTile(
                  title: Text(
                    '${item.row['team_name']} · ${item.row['title']}',
                  ),
                  subtitle: Text('${item.label}\n${item.detail}'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => Navigator.pop(ctx, item),
                ),
              ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null) return;
    try {
      final row = selected.row;
      final Json team = (await widget.api.call(me, 'teams', {
        'op': 'detail',
        'team': row['team'],
      }))['detail'];
      if (!mounted) return;
      final task = (team['tasks'] as List)
          .cast<Json>()
          .where((t) => t['id'] == row['task'])
          .firstOrNull;
      if (task == null || task['progress'][team['me']] == null) {
        throw const ConnectionFailure('任务或负责人已变化。');
      }
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) =>
              MeetingPage(api: widget.api, me: me, team: team, task: task),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e is ConnectionFailure ? e.message : '暂时无法读取团队任务。'),
          ),
        );
      }
    } finally {
      _sync();
    }
  }

  @override
  Widget build(BuildContext context) => _items.isEmpty
      ? const SizedBox.shrink()
      : IconButton(
          tooltip: '团队日程变化',
          onPressed: _show,
          icon: Badge.count(
            count: _items.length,
            child: const Icon(Icons.event_repeat_outlined),
          ),
        );
}
