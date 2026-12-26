import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'energy_store.dart';
import 'itinerary.dart';

final habitMemoryProvider = AsyncNotifierProvider<HabitController, HabitMemory>(
  HabitController.new,
);

/// Owns the separate local habit record. Writes are queued so rapid taps and a
/// just-saved schedule edit never overwrite each other.
class HabitController extends AsyncNotifier<HabitMemory> {
  Future<void> _tail = Future.value();

  @override
  Future<HabitMemory> build() async {
    final raw = await ref
        .watch(energyStoreProvider)
        .read(HabitMemory.storageKey);
    return HabitMemory.fromJson(raw);
  }

  Future<void> _update(HabitMemory Function(HabitMemory) change) {
    final next = _tail.then((_) async {
      final store = ref.read(energyStoreProvider);
      final current =
          state.asData?.value ??
          HabitMemory.fromJson(await store.read(HabitMemory.storageKey));
      final updated = change(current);
      if (identical(updated, current)) return;
      await store.save(HabitMemory.storageKey, updated.toJson());
      if (ref.mounted) state = AsyncData(updated);
    });
    _tail = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> setEnabled(bool value) =>
      _update((memory) => memory.withEnabled(value));

  Future<void> setTightness(DateTime day, DayTightness? value) => _update(
    (memory) => memory.enabled
        ? memory.withTightness(day, value).pruned(DateTime.now())
        : memory,
  );

  Future<void> clear() =>
      _update((memory) => HabitMemory(enabled: memory.enabled));

  Future<void> recordReschedule({
    required DateTime day,
    required List<ItineraryTask> before,
    required List<ItineraryTask> after,
    required String taskId,
  }) => _update(
    (memory) => recordHabitReschedule(
      memory,
      day: day,
      before: before,
      after: after,
      taskId: taskId,
    ).pruned(DateTime.now()),
  );

  Future<void> remember(MemoryDraft draft) => _update((memory) {
    if (!memory.enabled) throw StateError('Learning paused');
    return draft.apply(memory);
  });

  Future<void> forgetPlace(PlaceKey key) =>
      _update((m) => m.copyWith(personal: m.personal.setPlace(key, null)));

  Future<void> enableChoices(bool enabled) => _update(
    (m) => m.copyWith(personal: m.personal.change(learning: enabled)),
  );

  Future<void> clearChoices() => _update(
    (m) => m.copyWith(personal: m.personal.change(choices: const {})),
  );

  Future<void> recordChoice(MoveChoice choice) => _update(
    (m) => m.enabled && m.personal.learning
        ? m.copyWith(personal: m.personal.record(DateTime.now(), choice))
        : m,
  );

  Future<void> setSlot(EnergyKind kind, HabitSlot? slot) =>
      _update((memory) => memory.setSlot(kind, slot));

  Future<void> recordTiming(DateTime day, String id, bool complete) => _update((
    memory,
  ) {
    final now = DateTime.now();
    if (day.isAfter(DateTime(now.year, now.month, now.day))) return memory;
    return memory.withTiming(day, id, memory.enabled && complete).pruned(now);
  });

  Future<void> forgetTimings(Iterable<({DateTime day, String id})> refs) =>
      _update((memory) {
        for (final item in refs) {
          memory = memory.withTiming(item.day, item.id, false);
        }
        return memory;
      });

  Future<void> removeTask(DateTime day, String taskId) => _update(
    (memory) =>
        memory.withMove(day, taskId, null).withTiming(day, taskId, false),
  );
}
