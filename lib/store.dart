import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// mph and miles, or km/h and km (Advanced). Speeds are kept in mph and shown in these.
abstract final class Units {
  static bool get km => Store.get('laps.units') == 'km';
  static String get speed => km ? 'km/h' : 'mph';
  static String get dist => km ? 'km' : 'mi';
  static double get distM => km ? 1000 : 1609.344;
  static double fromMph(num mph) => km ? mph * 1.609344 : mph.toDouble();
}

/// Settings, the run in progress and the history, kept on the phone.
class Store {
  static SharedPreferences? _p;
  static Future<void> init() async => _p ??= await SharedPreferences.getInstance();

  static dynamic get(String k) {
    final s = _p?.getString(k);
    if (s == null) return null;
    try {
      return jsonDecode(s);
    } catch (_) {
      return null;
    }
  }

  static Future<void> set(String k, Object? v) async {
    if (_p == null) return;
    if (v == null) {
      await _p!.remove(k);
    } else {
      await _p!.setString(k, jsonEncode(v));
    }
  }

  static bool flag(String k) => _p?.getBool(k) ?? false;
  static Future<void> setFlag(String k) async => _p?.setBool(k, true);

  static List<Map<String, dynamic>> history() => [
    for (final e in (get('laps.history') as List? ?? [])) (e as Map).cast<String, dynamic>(),
  ];

  static Map<String, dynamic> _replays() => (get('laps.replays') as Map?)?.cast<String, dynamic>() ?? {};

  static Map<String, dynamic>? replay(int id) => (_replays()['$id'] as Map?)?.cast<String, dynamic>();

  static Future<void> saveHistory(List<Map<String, dynamic>> h, {Map<String, dynamic>? replay}) async {
    final kept = h.take(200).toList();
    final ids = {for (final e in kept) '${e['id']}'};
    final prior = _replays();
    final next = <String, dynamic>{
      if (kept.isNotEmpty && replay != null) '${kept.first['id']}': replay,
      for (final e in prior.entries)
        if (ids.contains(e.key) && (replay == null || e.key != '${kept.first['id']}')) e.key: e.value,
    };
    final a = set('laps.history', kept);
    final b = set('laps.replays', next.isEmpty ? null : Map.fromEntries(next.entries.take(3)));
    await Future.wait([a, b]);
  }

  /// Tracks sensed on earlier runs: where they lie, their shape, which way you ran.
  static List<Map<String, dynamic>> tracks() => [
    for (final e in (get('laps.tracks') as List? ?? [])) (e as Map).cast<String, dynamic>(),
  ];
  static Future<void> saveTracks(List<Map<String, dynamic>> t) => set('laps.tracks', t);

  /// The track used last.
  static Map<String, dynamic>? lastTrack() => (tracks()..sort(byUse)).firstOrNull;
  static int byUse(Map<String, dynamic> a, Map<String, dynamic> b) =>
      ((b['used'] as num?) ?? 0).compareTo((a['used'] as num?) ?? 0);
}
