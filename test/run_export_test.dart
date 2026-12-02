import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:laps/engine.dart';
import 'package:laps/goal.dart';
import 'package:laps/main.dart';
import 'package:laps/run_export.dart';
import 'package:laps/store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = 1796000000000;
  final old = <String, dynamic>{
    'id': id,
    'el': 60000,
    'metres': 400,
    'n': 1,
    'laps': [60000],
    'pts': [
      [10, 20],
    ],
  };

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Store.init();
  });

  test('older saved history exports the route without pretending to have raw fixes', () {
    final j = jsonDecode(RunExport.encode(old, null)) as Map;
    expect(j['version'], 1);
    expect(j['history'], old);
    expect(j['raw_gps'], isNull);
    expect(RunExport.fileName(old), matches(r'^run-laps-[0-9T-]+\.json$'));
  });

  test('capture survives a restore and contains rejected fixes and the original timestamps', () {
    final r = Run(1, id)
      ..recordFixes = true
      ..fixLogFromStart = true;
    feed(r, const Fix(33, -117, 250, id + 1000, spd: 5, spdAcc: double.nan));
    expect(r.trace, isEmpty);
    final restored = Run.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    feed(restored, const Fix(33, -117, 4, id + 2000));
    final raw = RunExport.details(restored, id + 1500);
    expect(raw['capture_started_with_run'], true);
    expect(raw['effective_stop_ms'], id + 1500);
    expect(raw['fixes'], [
      [id + 1000, 33, -117, 250, 5, null],
      [id + 2000, 33, -117, 4, null, null],
    ]);
  });

  test('deleting a run removes its raw capture and only the three latest captures are kept', () async {
    await Store.saveHistory([]);
    for (var i = 0; i < 4; i++) {
      await Store.saveHistory(
        [
          {'id': id + i},
          ...Store.history(),
        ],
        replay: {
          'fixes': [i],
        },
      );
    }
    expect(Store.replay(id), isNull);
    expect(Store.replay(id + 1)?['fixes'], [1]);
    await Store.saveHistory(Store.history().where((e) => e['id'] != id + 1).toList());
    expect(Store.replay(id + 1), isNull);
    expect(Store.replay(id + 2)?['fixes'], [2]);
  });

  Future<void> openExport(WidgetTester t, dynamic Function(MethodCall) handle) async {
    await Store.saveHistory([old]);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(const MethodChannel('laps'), (call) async {
      if (call.method == 'canSave') return false;
      if (call.method == 'appVersion') return '1.2.2 (5)';
      return handle(call);
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(const MethodChannel('laps'), null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await t.pumpWidget(
      MaterialApp(
        home: ProfilePage(goal: Goal.fromJson(null), running: false, onChanged: () {}),
      ),
    );
    Future<void> reveal(String label) async {
      final target = find.text(label).hitTestable();
      for (var i = 0; i < 12 && target.evaluate().isEmpty; i++) {
        await t.drag(find.byType(ListView).first, const Offset(0, -225));
        await t.pumpAndSettle();
      }
      expect(target, findsOneWidget);
    }

    await reveal('advanced +');
    await t.tap(find.text('advanced +'));
    await t.pumpAndSettle();
    expect(find.text('clockwise'), findsNothing);
    expect(find.text('counter-clockwise'), findsNothing);
    await reveal('developer +');
    expect(find.text('Export a run'), findsNothing);
    await t.tap(find.text('developer +'));
    await t.pumpAndSettle();
    await reveal('app version · 1.2.2 (5)');
    expect(find.text('app version · 1.2.2 (5)'), findsOneWidget);
    await reveal('Export a run');
    await t.tap(find.text('Export a run'));
    await t.pumpAndSettle();
    await t.tap(find.descendant(of: find.byType(BottomSheet), matching: find.text(whenOf(id, long: true))));
    await t.pumpAndSettle();
    expect(find.textContaining('no raw GPS fixes'), findsOneWidget);
  }

  testWidgets('Share JSON opens the native channel with a single JSON attachment', (t) async {
    Map? attachment;
    await openExport(t, (call) {
      if (call.method == 'shareRunJson') attachment = call.arguments as Map;
      return true;
    });
    await t.tap(find.text('Share JSON'));
    await t.pumpAndSettle();
    expect(attachment?['name'], RunExport.fileName(old));
    expect(jsonDecode(attachment?['json'] as String)['history']['id'], id);
    expect(find.textContaining('JSON copied'), findsNothing);
  });

  testWidgets('older Android builds fall back to copying the JSON', (t) async {
    String? copied;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
        return null;
      },
    );
    await openExport(t, (_) => throw MissingPluginException());
    await t.tap(find.text('Share JSON'));
    await t.pumpAndSettle();
    expect(jsonDecode(copied!)['history']['id'], id);
    expect(find.text('Share sheet unavailable on this build. JSON copied.'), findsOneWidget);
  });
}
