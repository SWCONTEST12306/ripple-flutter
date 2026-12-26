import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'habit_store.dart';
import 'itinerary.dart';
import 'plan_controller.dart';

class PersonalMemoryPage extends ConsumerStatefulWidget {
  const PersonalMemoryPage({super.key});
  @override
  ConsumerState<PersonalMemoryPage> createState() => _PersonalMemoryPageState();
}

class _PersonalMemoryPageState extends ConsumerState<PersonalMemoryPage> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  bool _busy = false;
  List<PlaceDiscovery>? _found;
  HabitController get controller => ref.read(habitMemoryProvider.notifier);

  @override
  void dispose() {
    _scroll.dispose();
    _text.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String success) async {
    if (_busy) return;
    setState(() => _busy = true);
    var message = success;
    try {
      await action();
    } catch (_) {
      message = '操作未完成，请重试。';
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (message.isNotEmpty) {
          ScaffoldMessenger.of(context)
            ..hideCurrentSnackBar()
            ..showSnackBar(SnackBar(content: Text(message)));
        }
      }
    }
  }

  Future<void> _discover() => _run(() async {
    final today = planDay(DateTime.now());
    final repo = ref.read(planRepositoryProvider);
    final days = await Future.wait([
      for (int i = 1; i <= HabitMemory.window; i++)
        repo.load(DateTime(today.year, today.month, today.day - i)),
    ]);
    _found = PersonalMemory.discover(days.map((d) => d.tasks));
  }, '');

  Future<void> _forget(String title, Future<void> Function() action) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: const Text('原来的日程会保留。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('忘记'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _run(action, '已忘记');
  }

  Widget _composer(HabitMemory memory) {
    final theme = Theme.of(context);
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('一句话记住', style: theme.textTheme.titleLarge),
            const SizedBox(height: 6),
            const Text('在本机识别见面地点、地点别名和活动时段。点选示例可修改，确认后长期生效。'),
            const SizedBox(height: 14),
            TextField(
              controller: _text,
              enabled: !_busy,
              maxLength: 120,
              maxLines: 3,
              minLines: 1,
              decoration: const InputDecoration(labelText: '想让涟漪记住什么？'),
            ),
            ValueListenableBuilder(
              valueListenable: _text,
              builder: (context, value, _) {
                if (value.text.trim().isEmpty) {
                  return Wrap(
                    spacing: 6,
                    children: [
                      for (final example in [
                        '和小明见面通常在图书馆',
                        '实验室就是计算机楼 403',
                        '我喜欢晚上编程',
                      ])
                        ActionChip(
                          label: Text(example),
                          onPressed: _busy ? null : () => _text.text = example,
                        ),
                    ],
                  );
                }
                final draft = MemoryDraft.parse(value.text);
                if (draft == null) {
                  return const Text(
                    '暂时没读懂。试试“和小明见面在图书馆”“实验室就是东楼”或“脑力类优先安排在上午”。',
                  );
                }
                final old = draft.previous(memory);
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(draft.summary, style: theme.textTheme.titleMedium),
                    if (old != null) Text('将替换原设置「$old」'),
                    if (draft is SlotDraft) const Text('可在记忆中心的「偏好时段」改回自动。'),
                    const SizedBox(height: 10),
                    FilledButton.icon(
                      icon: const Icon(Icons.check),
                      label: const Text('确认记住'),
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              await controller.remember(draft);
                              if (mounted) {
                                _text.clear();
                                FocusScope.of(this.context).unfocus();
                              }
                            }, '已记住 · ${draft.summary}'),
                    ),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _places(PersonalMemory memory) {
    final found = _found
        ?.where(
          (e) => !memory.places.containsKey((person: true, name: e.person)),
        )
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('人物与地点', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        const Text('添加行程时，填写一位参与人或在地点栏输入别名，即可查看地点建议。点「填入地点」才会修改表单。点已保存的条目可修改。'),
        for (final e in memory.places.entries)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              e.key.person ? Icons.person_outline : Icons.place_outlined,
            ),
            title: Text(e.key.name),
            onTap: _busy
                ? null
                : () {
                    _text.text = e.key.person
                        ? '和${e.key.name}见面在${e.value}'
                        : '${e.key.name}就是${e.value}';
                    _scroll.jumpTo(0);
                  },
            subtitle: Text(e.value),
            trailing: IconButton(
              tooltip: '忘记${e.key.name}',
              icon: const Icon(Icons.delete_outline),
              onPressed: _busy
                  ? null
                  : () => _forget(
                      '忘记「${e.key.name}」的地点？',
                      () => controller.forgetPlace(e.key),
                    ),
            ),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _busy ? null : _discover,
          icon: const Icon(Icons.manage_search),
          label: const Text('从过去 28 天查找常见地点'),
        ),
        if (found != null && found.isEmpty)
          const Text('暂无新建议。与同一人至少 3 天安排在同一地点，且超过有效天数的一半时才会推荐。'),
        for (final e in found ?? const <PlaceDiscovery>[])
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('${e.person} · ${e.location}'),
            subtitle: Text('${e.total} 天有明确地点，其中 ${e.days} 天在这里'),
            trailing: TextButton(
              onPressed: _busy
                  ? null
                  : () => _run(() async {
                      await controller.remember(
                        PlaceDraft((person: true, name: e.person), e.location),
                      );
                      _found?.remove(e);
                    }, '已记住见面地点'),
              child: const Text('记住'),
            ),
          ),
      ],
    );
  }

  Widget _decisions(PersonalMemory memory) {
    final today = DateTime.now();
    final votes = memory.recent(today);
    final earlier = votes.values.where((e) => e == MoveChoice.earlier).length;
    final preferred = memory.preference(today);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('学习重规划选择'),
          subtitle: const Text('同一项行程能以相同成本提前或推迟时，记录你确认采用的方向。每天保留最后一次有效选择。'),
          value: memory.learning,
          onChanged: _busy
              ? null
              : (v) => _run(
                  () => controller.enableChoices(v),
                  v ? '已开启决策学习' : '已暂停决策学习',
                ),
        ),
        Text('近 28 天 · 提前 $earlier 天，推迟 ${votes.length - earlier} 天'),
        Text(
          !memory.learning
              ? '已暂停，保留已有记录。'
              : preferred == null
              ? '至少记录 3 天，且一个方向占三分之二以上时生效。'
              : '其他条件相同时，优先展示${preferred.label}方案。',
        ),
        if (votes.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: const Text('查看选择记录'),
            children: [
              for (final d
                  in (votes.keys.toList()..sort((a, b) => b.compareTo(a))))
                ListTile(
                  dense: true,
                  title: Text(planDayKey(d)),
                  trailing: Text(votes[d]!.label),
                ),
            ],
          ),
        if (memory.choices.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: _busy
                  ? null
                  : () => _forget('清空重规划选择？', controller.clearChoices),
              child: const Text('清空选择记录'),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(habitMemoryProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('个人记忆')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: state.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (_, _) => TextButton(
                onPressed: () => ref.invalidate(habitMemoryProvider),
                child: const Text('读取失败，点此重试'),
              ),
              data: (memory) => ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 36),
                children: [
                  if (_busy) const LinearProgressIndicator(),
                  if (!memory.enabled)
                    const Text('安排习惯已暂停，请回到记忆中心开启「参考安排习惯」。')
                  else ...[
                    _composer(memory),
                    const SizedBox(height: 24),
                    _places(memory.personal),
                    const Divider(height: 32),
                    _decisions(memory.personal),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PlaceHint extends ConsumerWidget {
  const PlaceHint({super.key, required this.people, required this.location});
  final TextEditingController people, location;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final memory = ref.watch(habitMemoryProvider).asData?.value;
    if (memory == null || !memory.enabled || memory.personal.places.isEmpty) {
      return const SizedBox.shrink();
    }
    return ListenableBuilder(
      listenable: Listenable.merge([people, location]),
      builder: (context, _) {
        final entered = location.text.trim();
        final person = entered.isEmpty;
        final name = person ? people.text.trim() : entered;
        final place = memory.personal.places[(person: person, name: name)];
        if (place == null || place == entered) return const SizedBox.shrink();
        return Card.filled(
          margin: const EdgeInsets.only(top: 8),
          child: ListTile(
            title: Text(place),
            subtitle: Text(person ? '与$name见面的常用地点' : '地点别名 · $name'),
            trailing: TextButton(
              onPressed: () => location.text = place,
              child: const Text('填入地点'),
            ),
          ),
        );
      },
    );
  }
}
