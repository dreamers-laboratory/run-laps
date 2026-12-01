import 'dart:convert';

import 'engine.dart';

/// Versioned, single-run diagnostic data. Legacy history is never labelled raw GPS.
abstract final class RunExport {
  static const _fixColumns = ['time_ms', 'lat_deg', 'lon_deg', 'accuracy_m', 'speed_mps', 'speed_accuracy_mps'];

  static Map<String, dynamic> details(Run run, int stop) => {
    'capture_started_with_run': run.fixLogFromStart,
    'dropped_at_limit': run.fixLogDropped,
    'effective_stop_ms': stop,
    'default_direction': run.defDir,
    'initial_saved_track': run.fixLogSeed,
    'pause_intervals_ms': run.pauses,
    'lap_crossing_times_ms': run.laps,
    'fixes': run.fixLog,
  };

  static String fileName(Map<String, dynamic> history) {
    final stamp = DateTime.fromMillisecondsSinceEpoch(history['id'] as int, isUtc: true);
    final safe = stamp.toIso8601String().replaceAll(':', '-').split('.').first;
    return 'run-laps-$safe.json';
  }

  static String encode(Map<String, dynamic> history, Map<String, dynamic>? details) => jsonEncode({
    'schema': 'run-laps.replay',
    'version': 1,
    'history': history,
    'history_points': 'downsampled metres in the saved route or fitted-track frame, without per-point timestamps',
    'fix_columns': _fixColumns,
    // Useful for reproducing crossings around Stop: the engine still observes fixes during the hold.
    'stop_note': 'fixes can extend past the effective stop time while the Stop button is held',
    'raw_gps': details,
  });

  static bool hasRaw(Map<String, dynamic>? details) => (details?['fixes'] as List?)?.isNotEmpty ?? false;
}
