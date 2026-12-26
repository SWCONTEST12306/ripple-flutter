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

  Future<void> removeMove(DateTime day, String taskId) =>
      _update((memory) => memory.withMove(day, taskId, null));
}
