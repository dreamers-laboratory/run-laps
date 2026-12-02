// The track drawn as the average of your laps, any size of loop, GPS gaps, the infield, and the way round.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:laps/engine.dart';

import 'sim.dart';

/// A round-cornered rectangle (w x h, corners of radius c), counter-clockwise from the middle of one long side.
List<Pt> rounded(double w, double h, double c, {int per = 24}) {
  final pts = <Pt>[];
  final cs = [
    (w / 2 - c, h / 2 - c, 0.0),
    (-w / 2 + c, h / 2 - c, 0.5),
    (-w / 2 + c, -h / 2 + c, 1.0),
    (w / 2 - c, -h / 2 + c, 1.5),
  ];
  pts.add(Pt(w / 2, 0));
  for (final (x, y, a0) in cs) {
    for (var i = 0; i <= per; i++) {
      final a = (a0 + 0.5 * i / per) * math.pi;
      pts.add(Pt(x + c * math.cos(a), y + c * math.sin(a)));
    }
  }
  pts.add(Pt(w / 2, 0));
  return pts;
}

double perimeterOf(List<Pt> p) {
  var s = 0.0;
  for (var i = 1; i < p.length; i++) {
    s += p[i].dist(p[i - 1]);
  }
  return s;
}

double distToLine(Pt q, List<Pt> p) {
  var best = double.infinity;
  for (var i = 1; i < p.length; i++) {
    final a = p[i - 1], b = p[i], dx = b.x - a.x, dy = b.y - a.y, l2 = dx * dx + dy * dy;
    final t = l2 == 0 ? 0.0 : (((q.x - a.x) * dx + (q.y - a.y) * dy) / l2).clamp(0.0, 1.0);
    best = math.min(best, Pt(a.x + t * dx, a.y + t * dy).dist(q));
  }
  return best;
}

/// The average line on the ground (the sim's frame), at each bin.
List<Pt> drawnLine(Run r) => [
  for (var b = 0; b < avgBins; b++)
    () {
      final u = (b + 0.5) / avgBins, p = r.oval.along(u), n = r.oval.normalAt(u), d = avgAt(r.avg, u);
      return groundOf(r, r.geo!.invert(Pt(p.x - n.x * d, p.y - n.y * d)));
    }(),
];

void main() {
  final summary = <String>[];
  tearDownAll(() {
    // ignore: avoid_print
    print('\n${summary.join('\n')}');
  });

  test('a round track (98 x 130 m, no standard shape): the drawn line is the average of the laps', () {
    final shape = rounded(98, 130, 34);
    final perim = perimeterOf(shape);
    final errs = <double>[], lens = <double>[], early = <double>[];
    for (var seed = 1; seed <= 12; seed++) {
      final laps = Polyline([for (var i = 0; i < 6; i++) ...shape.sublist(i == 0 ? 0 : 1)]);
      Run? mid;
      final out = runCourse(laps, laps.length - 20, seed: seed, sigma: 3, drift: 3, acc: 7);
      final r = out.r;
      expect(out.offAt, isEmpty, reason: 'seed $seed');
      expect(r.laps.length, 5, reason: 'seed $seed');
      expect(r.avgN, 5, reason: 'seed $seed');
      final line = drawnLine(r), e = [for (final q in line) distToLine(q, shape)];
      errs.add(e.reduce((a, b) => a + b) / e.length);
      lens.add((r.L - perim) / perim);
      // lap 1 only: the first guess is drawn lighter, the line is still close
      mid = runCourse(Polyline(shape), 0.9 * perim, seed: seed, sigma: 3, drift: 3, acc: 7).r;
      if (mid.avg != null && mid.geo != null) {
        final e1 = [for (final q in drawnLine(mid)) distToLine(q, shape)];
        early.add(e1.reduce((a, b) => a + b) / e1.length);
      }
      expect(mid.avgN, 0);
    }
    summary.add(
      'round track ${perim.round()} m: drawn line off by ${pct(errs, .5).toStringAsFixed(1)} m on average '
      '(p95 ${pct(errs, .95).toStringAsFixed(1)}) after 5 laps, ${pct(early, .5).toStringAsFixed(1)} m '
      '(p95 ${pct(early, .95).toStringAsFixed(1)}) 90% into lap 1; lap length off by '
      '${(pct([for (final v in lens) v.abs()], .5) * 100).toStringAsFixed(1)}% (p95 ${(pct([for (final v in lens) v.abs()], .95) * 100).toStringAsFixed(1)}%)',
    );
    expect(pct(errs, .95), lessThan(1.5));
    expect(pct([for (final v in lens) v.abs()], .95), lessThan(0.015));
    expect(early.length, 12); // an outline is there before lap 1 ends
    expect(pct(early, .95), lessThan(5));
  });

  test('a fast runner (14.5 mph) on a round track: the lap does not read short', () {
    final shape = rounded(98, 130, 34), perim = perimeterOf(shape), errs = <double>[];
    for (var seed = 1; seed <= 8; seed++) {
      final laps = Polyline([for (var i = 0; i < 6; i++) ...shape.sublist(i == 0 ? 0 : 1)]);
      final r = runCourse(laps, laps.length - 20, seed: seed, sigma: 1.5, acc: 6, speed: (m, t) => 6.5).r;
      errs.add((r.L - perim) / perim);
    }
    summary.add('a fast runner: lap length off by ${(pct(errs, .5) * 100).toStringAsFixed(1)}%');
    // an average of 5 fixes cut the bends: 1.8% short at this pace
    expect(pct([for (final e in errs) e.abs()], .95), lessThan(0.01));
  });

  // 2.5 times round: a long, nearly straight stretch can read as leaving (off) on the first time round,
  // then the loop closes, it is the track, and laps count from where you join it
  test('a mile loop counts laps: any size of loop is a track', () {
    final circle = [
      for (var i = 0; i <= 900; i++)
        Pt(256 * math.cos(i * 2 * math.pi / 360) - 256, 256 * math.sin(i * 2 * math.pi / 360)),
    ];
    final errs = <double>[];
    for (var seed = 1; seed <= 8; seed++) {
      final c = Polyline(circle);
      final out = runCourse(c, c.length - 30, seed: seed, sigma: 3, drift: 3, acc: 7);
      expect(out.offAt.isEmpty || !out.offAt.last.$2, isTrue, reason: 'seed $seed ${out.offAt}');
      expect(out.r.laps, isNotEmpty, reason: 'seed $seed');
      errs.add(((stats(out.r, out.t, fracs(out.r)).metres - out.metres) / out.metres).abs());
    }
    summary.add(
      'a mile loop: distance off by ${(pct(errs, .5) * 100).toStringAsFixed(1)}% (p95 ${(pct(errs, .95) * 100).toStringAsFixed(1)}%)',
    );
    expect(pct(errs, .95), lessThan(0.03));
  });

  test('GPS gone for 90 s: you stayed on the track, laps and distance come from the time away', () {
    final errs = <double>[];
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(2), truth = Geo.centred(seed * 0.5, 0, 0), c = OnTrack(o, truth, o.uFinish, 1);
      final r = Run(2, 0);
      final gn = Gnss(seed, sigma: 3, drift: 3);
      var m = 0.0, t = 0, truthLaps = 0;
      while (m < 6 * o.perim + 100) {
        m += 3.4;
        t += 1000;
        truthLaps = (m / o.perim).floor();
        if (t >= 300000 && t < 390000) continue; // in lap 3: no GPS for 90 s (about 300 m)
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 7, spd: 3.4));
      }
      expect(r.laps.length, truthLaps, reason: 'seed $seed');
      expect(r.off, isFalse);
      // nothing drawn across the infield: the pen is lifted over the gap
      expect(r.trace.contains(null), isTrue);
      errs.add(((stats(r, t, fracs(r)).metres - m) / m).abs());
    }
    summary.add(
      '90 s GPS gap: distance off by ${(pct(errs, .5) * 100).toStringAsFixed(1)}% (p95 ${(pct(errs, .95) * 100).toStringAsFixed(1)}%)',
    );
    expect(pct(errs, .95), lessThan(0.02));
  });

  test('fixes much worse than the phone\'s usual are left out: you went along the track between good ones', () {
    final errs = <double>[], far = <double>[];
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(2), truth = Geo.centred(seed * 0.7, 0, 0), c = OnTrack(o, truth, o.uFinish + 60 / o.perim, 1);
      final r = Run(2, 0), good = Gnss(seed, sigma: 3, drift: 3), bad = math.Random(seed * 13);
      double g() => math.sqrt(-2 * math.log(bad.nextDouble() + 1e-12)) * math.cos(2 * math.pi * bad.nextDouble());
      var m = 0.0, t = 0, left = 0, next = 300.0, goodN = 0;
      // a 15 s burst every 300 m: fixes 15 m out (reflections off the stands) that the phone calls ~22 m
      while (m < 10 * o.perim || goodN < 3) {
        m += 3.4;
        t += 1000;
        var q = good.noisy(c.at(m), 1), acc = 6.0;
        if (m >= next) {
          left = 15;
          next += 300;
        }
        goodN++;
        if (left > 0) {
          left--;
          goodN = 0;
          q = Pt(q.x + 15 * g(), q.y + 15 * g());
          acc = 18 + 8 * bad.nextDouble();
        }
        feed(r, fixAt(q, t, acc: acc, spd: 3.4));
      }
      expect(r.off, isFalse, reason: 'seed $seed');
      expect(r.laps.length, inInclusiveRange((m / o.perim).floor() - 1, (m / o.perim).floor()), reason: 'seed $seed');
      errs.add(((stats(r, t, fracs(r)).metres - m) / m).abs());
      // the path drawn: good fixes only
      for (final q in r.trace.whereType<Pt>()) {
        final e = truth.apply(groundOf(r, q));
        far.add(o.sd(e.x, e.y).abs());
      }
    }
    summary.add(
      'bursts of poor fixes: distance off by ${(pct(errs, .5) * 100).toStringAsFixed(2)}% (p95 ${(pct(errs, .95) * 100).toStringAsFixed(2)}%), '
      'path drawn within ${pct(far, .99).toStringAsFixed(1)} m of the lane (p99)',
    );
    expect(pct(errs, .95), lessThan(0.005));
    expect(pct(far, .99), lessThan(10)); // the poor fixes, drawn, reach 20 m and more
  });

  test('a phone that always says ~20 m keeps every fix', () {
    final o = Oval.lane(1), c = OnTrack(o, Geo.centred(0.3, 0, 0), o.uFinish, 1);
    final out = runCourse(c, 3 * o.perim + 40, sigma: 4, acc: 20);
    expect(out.r.laps.length, 3);
    expect(out.r.trace.whereType<Pt>().length, greaterThan(250));
  });

  // closed: swiped away from recent apps, stopped by Android for memory, or crashed (the screen off is not closed)
  test('the app closed mid-run and opened again: the laps run meanwhile count', () {
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(2),
          c = OnTrack(o, Geo.centred(seed * 0.6, 0, 0), o.uFinish, 1),
          gn = Gnss(seed, sigma: 3, drift: 3);
      var r = Run(2, 0);
      var m = 0.0, t = 0;
      for (; m < 2.5 * o.perim; m += 3.4, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 7, spd: 3.4));
      }
      // saved every 15 s; closed 10 s after the last save, opened again 2 minutes later, still running
      r = Run.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
      for (var k = 0; k < 130; k++, m += 3.4, t += 1000) {}
      for (; m < 6 * o.perim + 40; m += 3.4, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 7, spd: 3.4));
      }
      expect(r.laps.length, 6, reason: 'seed $seed');
    }
  });

  test('the app opened again 20 minutes later, standing where it closed: no laps are made up', () {
    final o = Oval.lane(1), c = OnTrack(o, Geo.centred(0.4, 0, 0), o.uFinish, 1), gn = Gnss(3, sigma: 2);
    var r = Run(1, 0);
    var m = 0.0, t = 0;
    for (; m < 1.6 * o.perim; m += 3.4, t += 1000) {
      feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 5, spd: 3.4));
    }
    r = Run.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    t += 20 * 60000;
    for (var k = 0; k < 10; k++, t += 1000) {
      feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 5, spd: 0));
    }
    expect(r.laps.length, 1);
    for (; m < 2.6 * o.perim; m += 3.4, t += 1000) {
      feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 5, spd: 3.4));
    }
    expect(r.laps.length, 2);
  });

  test('closed while passing the start: that lap still counts when it opens again', () {
    var hit = 0;
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(2),
          c = OnTrack(o, Geo.centred(seed * 0.6, 0, 0), o.uFinish, 1),
          gn = Gnss(seed, sigma: 3, drift: 3);
      var r = Run(2, 0);
      var m = 0.0, t = 0;
      for (; m < 2.3 * o.perim && !(m > 1.5 * o.perim && r.win != null && fracs(r).dist > 1); m += 3.4, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 7, spd: 3.4));
      }
      if (r.win == null) continue; // closed just past the start, the pass not yet settled
      hit++;
      r = Run.fromJson(jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
      for (var k = 0; k < 10; k++, m += 3.4, t += 1000) {}
      for (; m < 2.6 * o.perim; m += 3.4, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 7, spd: 3.4));
      }
      expect(r.laps.length, 2, reason: 'seed $seed');
    }
    expect(hit, greaterThan(6));
  });

  test('GPS gone just after Start, back a little ahead: no lap is made up', () {
    final o = Oval.lane(1), c = OnTrack(o, Geo.centred(0.4, 0, 0), o.uFinish, 1);
    final first = Run(1, 0);
    var t = 0;
    for (var m = 0.0; m < 3.2 * o.perim; m += 3.4, t += 1000) {
      feed(first, fixAt(c.at(m), t, acc: 5, spd: 3.4));
    }
    final r = Run(1, 0, tracks: [trackOf(first, t)!]);
    for (t = 0; t <= 5000; t += 1000) {
      feed(r, fixAt(c.at(t == 0 ? 0 : -2), t, acc: 5, spd: 0)); // the start, then GPS puts you 2 m behind it
    }
    for (t = 13000; t < 20000; t += 1000) {
      feed(r, fixAt(c.at(8 + (t - 13000) / 1000 * 3.4), t, acc: 5, spd: 3.4));
    }
    expect(r.laps, isEmpty);
  });

  test('a square-ends track kept from a run: lap 1 next time reads its lap, not its oval\'s', () {
    final k = stocks.firstWhere((s) => s.name.contains('square'));
    final p = stockPath(k, laneRadius(4) - kerbRadius), loop = Polyline([for (var i = 0; i < 5; i++) ...p, p.first]);
    final per = Polyline([...p, p.first]).length;
    final first = Run(4, 0), gn = Gnss(2, sigma: 2);
    var t = 0;
    for (var m = 0.0; m < 3.3 * per; m += 3.4, t += 1000) {
      feed(first, fixAt(gn.noisy(loop.at(m), 1), t, acc: 6, spd: 3.4));
    }
    final kept = trackOf(first, t)!;
    expect(kept['std'], false);
    final r = Run(4, 0, tracks: [kept]);
    for (var (m, t) = (0.0, 0); m < 0.5 * per; m += 3.4, t += 1000) {
      feed(r, fixAt(gn.noisy(loop.at(m), 1), t, acc: 6, spd: 3.4));
      if (r.geo != null) expect((r.L - per).abs() / per, lessThan(0.02), reason: 'L ${r.L} at $m m');
    }
  });

  test('a run saved by 1.2.2 (no lap boundaries) opens again and keeps counting', () {
    final o = Oval.lane(2), c = OnTrack(o, Geo.centred(1, 0, 0), o.uFinish, 1), gn = Gnss(4, sigma: 2);
    var r = Run(2, 0);
    var m = 0.0, t = 0;
    for (; m < 2.4 * o.perim; m += 3.4, t += 1000) {
      feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 6, spd: 3.4));
    }
    final j = jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>;
    for (final key in ['lapIdx', 'traceFrom', 'seenT', 'prevT', 'prevP', 'cur', 'stock', 'stockL', 'win', 'lapsFrom']) {
      j.remove(key);
    }
    r = Run.fromJson(j);
    for (; m < 4.4 * o.perim; m += 3.4, t += 1000) {
      feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 6, spd: 3.4));
    }
    stopAt(r, t);
    expect(r.laps.length, 4);
    expect(r.lapIdx.length, r.laps.length);
  });

  test('standing still while GPS is gone, back 15 m behind: no lap is made up', () {
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(2), c = OnTrack(o, Geo.centred(seed * 0.5, 0, 0), o.uFinish, 1);
      final r = Run(2, 0), gn = Gnss(seed, sigma: 1);
      var m = 0.0, t = 0;
      for (; m < 2.9 * o.perim; m += 3.4, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 5, spd: 3.4));
      }
      t += 12000; // 12 s without GPS, standing
      for (var i = 0; i < 10; i++, t += 1000) {
        feed(r, fixAt(gn.noisy(c.at(m - 15), 1), t, acc: 5, spd: 0));
      }
      expect(r.laps.length, 2, reason: 'seed $seed');
    }
  });

  test('stepping into the infield is not off the track', () {
    for (var seed = 1; seed <= 12; seed++) {
      final o = Oval.lane(1), truth = Geo.centred(seed * 0.7, 0, 0), track = OnTrack(o, truth, o.uFinish, 1);
      // 1.5 laps, 35 m into the infield and about for a minute, back, 2 laps
      final uL = o.uFinish + 600 / o.perim, leave = track.at(600), e = truth.apply(leave), n = outward(o, uL);
      final inside = truth.invert(Pt(e.x - n.x * 35, e.y - n.y * 35));
      final wander = Polyline([
        leave,
        inside,
        Pt(inside.x + 30, inside.y),
        Pt(inside.x + 30, inside.y + 30),
        inside,
        leave,
      ]);
      final out = runCourse(
        Joined([(track, 600), (wander, wander.length), (OnTrack(o, truth, uL, 1), 2 * o.perim)]),
        600 + wander.length + 2 * o.perim,
        seed: seed,
        sigma: 3,
        drift: 3,
        acc: 7,
      );
      expect(out.offAt, isEmpty, reason: 'seed $seed');
      expect(out.r.laps.length, 3, reason: 'seed $seed');
    }
  });

  test('the way round is known within the first bend, and never guessed wrong on a straight', () {
    final into = <double>[];
    var wrong = 0;
    for (final dir in [1, -1]) {
      for (final (sg, dr) in [(3.0, 3.0), (6.0, 0.0)]) {
        for (var seed = 1; seed <= 12; seed++) {
          // from the middle of a straight: 42 m to the first bend whichever way you go
          final o = Oval.lane(2), c = OnTrack(o, Geo.centred(seed * 0.9, 0, 0), o.uFinish - 42.2 / o.perim, dir);
          final r = Run(2, 0);
          final gn = Gnss(seed, sigma: sg, drift: dr);
          double? right;
          for (var m = 0.0, t = 0; m < 300; m += 3.4, t += 1000) {
            feed(r, fixAt(gn.noisy(c.at(m), 1), t, acc: 4 + sg, spd: 3.4));
            if (r.dir == dir) {
              right ??= m;
            } else {
              right = null;
              if (dir == 1) wrong++; // the default was right: any change is a wrong guess
            }
          }
          expect(right, isNotNull, reason: 'dir $dir seed $seed');
          if (dir == -1) into.add(right! - 42);
        }
      }
    }
    summary.add(
      'the way round (clockwise, against the default): right for good ${pct(into, .5).round()} m into the first bend '
      '(p95 ${pct(into, .95).round()}); wrong guesses counter-clockwise: $wrong fixes',
    );
    expect(pct(into, .95), lessThan(90)); // registration alone took 90 to 180 m into the bend
    expect(wrong, 0);
  });
}
