import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'itinerary.dart';
import 'plan_controller.dart';

final energyInputProvider = Provider.autoDispose.family<EnergyInput?, DateTime>(
  (ref, day) {
    final profile = ref.watch(energyProfileProvider);
    final history = ref.watch(energyFeedbackProvider(day));
    final learned = ref.watch(energyMemoryProvider(day));
    if (profile.isLoading || history.isLoading || learned.isLoading) {
      return null;
    }
    final now = DateTime.now();
    return EnergyInput(
      profile.asData?.value ?? const EnergyProfile(),
      history.asData?.value.general ?? const {},
      specific: history.asData?.value.specific ?? const {},
      memory: learned.asData?.value ?? const EnergyMemory(),
      from: day == planDay(now) ? now.hour * 60 + now.minute : 0,
      fallback: profile.hasError || history.hasError || learned.hasError,
    );
  },
);

final energyProfileProvider =
    AsyncNotifierProvider<ProfileController, EnergyProfile>(
      ProfileController.new,
    );
final energyFeedbackProvider = AsyncNotifierProvider.autoDispose
    .family<FeedbackController, EnergyLog, DateTime>(FeedbackController.new);

class EnergyStore {
  final _prefs = SharedPreferencesAsync();

  Future<Map<String, dynamic>> read(String key) async {
    final raw = await _prefs.getString(key);
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw);
      if (map is Map<String, dynamic>) return map;
    } on FormatException {
      // Discard malformed estimates independently of the itinerary.
    }
    return {};
  }

  Future<void> save(String key, Map<String, dynamic> map) =>
      _prefs.setString(key, jsonEncode(map));
}

final energyStoreProvider = Provider((ref) => EnergyStore());

class ProfileController extends AsyncNotifier<EnergyProfile> {
  static const _key = 'ripple.energy.profile.v1';
  @override
  Future<EnergyProfile> build() async =>
      EnergyProfile.fromJson(await ref.watch(energyStoreProvider).read(_key));
  Future<void> save(EnergyProfile profile) async {
    if (profile.error != null) throw FormatException(profile.error!);
    await ref.read(energyStoreProvider).save(_key, profile.toJson());
    if (ref.mounted) state = AsyncData(profile);
  }
}

String _feedbackKey(DateTime day) =>
    'ripple.energy.feedback.v1.${planDayKey(day)}';

class FeedbackController extends AsyncNotifier<EnergyLog> {
  FeedbackController(this.day);
  final DateTime day;
  @override
  Future<EnergyLog> build() async => EnergyLog.fromJson(
    await ref.watch(energyStoreProvider).read(_feedbackKey(day)),
  );

  Future<void> record(
    int minute,
    EnergyMood? mood, {
    EnergyAxis? axis,
    List<int>? baseline,
  }) async {
    final updated = state.requireValue.change(
      minute,
      mood,
      axis: axis,
      baseline: baseline,
    );
    await ref
        .read(energyStoreProvider)
        .save(_feedbackKey(day), updated.toJson());
    if (!ref.mounted) return;
    state = AsyncData(updated);
    if (day.isBefore(planDay(DateTime.now()))) ref.invalidate(_historyProvider);
  }
}

final learningSettingsProvider =
    AsyncNotifierProvider<LearningController, LearningSettings>(
      LearningController.new,
    );

class LearningController extends AsyncNotifier<LearningSettings> {
  static const key = 'ripple.energy.learning.v3';
  @override
  Future<LearningSettings> build() async =>
      LearningSettings.fromJson(await ref.watch(energyStoreProvider).read(key));
  Future<void> save(LearningSettings settings) async {
    await ref.read(energyStoreProvider).save(key, settings.toJson());
    if (ref.mounted) state = AsyncData(settings);
  }
}

// Read completed dates once per observation window, not once per candidate.
final _historyProvider = FutureProvider.autoDispose
    .family<Map<DateTime, EnergyLog>, DateTime>((ref, end) async {
      final store = ref.watch(energyStoreProvider);
      final days = [
        for (var d = 1; d <= EnergyMemory.window; d++)
          DateTime(end.year, end.month, end.day - d),
      ];
      final logs = await Future.wait(
        days.map(
          (day) async =>
              EnergyLog.fromJson(await store.read(_feedbackKey(day))),
        ),
      );
      return Map.fromIterables(days, logs);
    });

final energyMemoryProvider = FutureProvider.autoDispose
    .family<EnergyMemory, DateTime>((ref, day) async {
      final today = planDay(DateTime.now());
      final end = day.isBefore(today) ? day : today;
      final settings = await ref.watch(learningSettingsProvider.future);
      if (!settings.enabled || !ref.mounted) {
        return EnergyMemory(settings: settings);
      }
      final (history, base) = await (
        ref.watch(_historyProvider(end).future),
        ref.watch(energyProfileProvider.future),
      ).wait;
      return EnergyMemory.learn(
        history: history,
        profile: base,
        today: today,
        target: day,
        settings: settings,
      );
    });
