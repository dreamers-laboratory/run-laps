// GPS fixes in, laps out. A lap is timed at your pass by the start. Until GPS has seen a bend the
// track is assumed: a standard 400 m track, your way round, started at the finish line.
import 'dart:math' as math;

import 'track.dart';

export 'track.dart';

const double mile = 1609.344;
const double mpsToMph = 3600 / mile;

/// The caps: the world records run 20% faster. 100 m in 9.58 s for any moment, 400 m in 43.03 s for a lap.
const double maxMps = 1.2 * 100 / 9.58, maxLapMps = 1.2 * 400 / 43.03;
const double _earth = 6371008.8, _k = math.pi / 180;

class Fix {
  final double lat, lon, acc;
  final int t; // ms
  final double? spd, spdAcc; // m/s, the chip's Doppler speed when it has one
  const Fix(this.lat, this.lon, this.acc, this.t, {this.spd, this.spdAcc});

  List<num?> toRecord() {
    double? finite(double? v) => v != null && v.isFinite ? v : null;
    return [t, finite(lat), finite(lon), finite(acc), finite(spd), finite(spdAcc)];
  }
}

/// The fixes near the start, for timing a pass.
class Win {
  double d = double.infinity;
  int t;
  double since;
  final List<List<double>> pts = []; // [t, x, y] from the start
  int after = 0;
  Win(this.t, this.since);
}

/// Where you are in this lap: shown (the dot) and for distance.
class Frac {
  final double show, dist;
  const Frac(this.show, this.dist);
  static const zero = Frac(0, 0);
  List<double> toJson() => [show, dist];
  static Frac fromJson(List<dynamic> j) => Frac((j[0] as num).toDouble(), (j[1] as num).toDouble());
}

/// Your path, a point at least 8 m from the last, with the distance run to each.
class Dec {
  final List<Pt> p = [];
  final List<double> s = [];
  bool fromStart = true;
  bool add(Pt q) {
    if (p.isNotEmpty && q.dist(p.last) < 8) return false;
    s.add(p.isEmpty ? 0 : s.last + q.dist(p.last));
    p.add(q);
    return true;
  }

  void clear() {
    p.clear();
    s.clear();
    fromStart = false;
  }

  /// Index of the first point of the last len metres.
  int from(double len) {
    var i = s.length - 1;
    while (i > 0 && s.last - s[i - 1] <= len) {
      i--;
    }
    return i;
  }
}

class Run {
  final int lane, t0, defDir;
  final List<Map<String, dynamic>> tracks; // tracks seen before, looked for at the first fix
  final List<List<int>> pauses = []; // [from, to]
  final List<List<num?>> fixLog = [];
  bool recordFixes = false, fixLogFromStart = false;
  int fixLogDropped = 0;
  Map<String, dynamic>? fixLogSeed;
  Map<String, double>? ref;
  Pt? start, cur, last, prevP, lastSm;
  int prevT = 0, lastSmT = 0, lastFixT = 0, lastLapT, tInBand = 0, seenT = 0;
  int lapsFrom; // when lap 1 began: the start, or the moment you joined the track
  int? crossT, reachedEl;
  List<Pt> buf = [];
  double since = 0, total = 0;
  final List<Pt?> trace = []; // local metres east/north; null = pen lifted
  final List<int> laps = [];
  final List<int> lapIdx = []; // the trace's length when each lap closed
  int traceFrom = 0; // the trace's length when lap 1 began
  List<double>? avg; // the track drawn: how far outside the oval (+) your laps ran, at avgBins steps round it
  int avgN = 0; // laps in that average (0: lap 1 is still under way, so it is a first guess)
  double? avgL; // the lap along that average (a sensed track only; a standard one is known to the centimetre)
  List<double>? stock; // lap 1: the kind of track your path fits (stocks), as offsets from the oval it was fitted on
  Oval? stockOn;
  double stockL = 0;
  int triedT = -1 << 40;
  ({Oval oval, Geo geo, List<double> off})? guess; // before a sure fit: drawn only, faint, never counted on
  int avgT = -1 << 40;
  Object? avgOf;
  final List<double> lapGps = [], lapTop = [], vbuf = []; // lapTop: m/s, each lap's fastest moment
  final List<double> accs = []; // the accuracy of the last 300 fixes (m)
  List<double>? cum; // the line's length share at each bin edge, for the line in cumOf
  (Oval, List<double>)? cumOf;
  bool armed = false;
  Win? win;
  double top = 0, lapTopNow = 0, speedNow = 0; // m/s
  double odo = 0, odoInBand = 0; // all distance moved, and at the last fix on the track
  Frac fracInBand = Frac.zero;

  Oval oval; // the line you run: your lane of a standard track, or the track as sensed
  Geo? geo; // where that oval lies on the ground
  int dir; // 1 counter-clockwise, -1 clockwise
  String sense = 'default'; // default | saved | sensed | refined
  double? uStart; // where the start is on the oval, once known
  int? sensedAt; // when the drawing last changed
  double senseS = 0, triedS = 0, anchorS = 0;
  int refinedAt = -1; // laps when last fitted whole
  bool anchored = true; // laps count from the start (false: you started off the track)
  bool notTrack = false; // going round a loop no track is the shape of

  bool off = false;
  int farN = 0, backN = 0, joinN = 0;
  double offM = 0, corrM = 0, leaveLapM = 0;
  Frac leaveFrac = Frac.zero;
  final List<List<num>> offSpans = []; // [from t, to t (-1 while off), offM at from, offM at to]
  final Dec dec = Dec();

  Run(this.lane, this.t0, {this.dir = 1, this.tracks = const []})
    : oval = Oval.lane(lane),
      defDir = dir,
      lastLapT = t0,
      lapsFrom = t0;

  double get L => avgL ?? oval.perim;

  /// The kind of track your path fits, while the oval is the one it was fitted on.
  List<double>? get stockLine => identical(stockOn, oval) ? stock : null;
  void _stockOnOval() => stockOn = stock == null ? null : oval;

  Map<String, dynamic> toJson() => {
    'lane': lane,
    't0': t0,
    'pauses': pauses,
    if (recordFixes) ...{
      'fixLog': fixLog,
      'fixLogFromStart': fixLogFromStart,
      'fixLogDropped': fixLogDropped,
      'fixLogSeed': fixLogSeed,
    },
    'ref': ref,
    'start': start?.toJson(),
    // where GPS last had you: reopened after the app was closed, the time away is filled like a GPS gap
    'seenT': seenT,
    'prevT': prevT,
    'prevP': prevP?.toJson(),
    'cur': cur?.toJson(),
    'since': since,
    'total': total,
    'trace': [for (final q in trace) q?.toJson()],
    'laps': laps,
    'lapIdx': lapIdx,
    'traceFrom': traceFrom,
    'avg': avg == null ? null : [for (final v in avg!) (v * 10).round() / 10],
    'avgN': avgN,
    'avgL': avgL,
    if (stockLine != null) 'stock': [for (final v in stock!) (v * 100).round() / 100],
    'stockL': stockL,
    'lapGps': lapGps,
    'lapTop': lapTop,
    'armed': armed,
    // passing the start when the app closed: the pass still counts when it opens again
    if (win != null) 'win': [win!.t, win!.since, win!.d.isFinite ? win!.d : null, win!.after, win!.pts],
    'lastLapT': lastLapT,
    'lapsFrom': lapsFrom,
    'reachedEl': reachedEl,
    'top': top,
    'lapTopNow': lapTopNow,
    'oval': [oval.r, oval.st],
    'geo': geo?.toJson(),
    'dir': dir,
    'defDir': defDir,
    'sense': sense,
    'uStart': uStart,
    'sensedAt': sensedAt,
    'anchored': anchored,
    'off': off,
    'offM': offM,
    'corrM': corrM,
    'leaveLapM': leaveLapM,
    'leaveFrac': leaveFrac.toJson(),
    'offSpans': offSpans,
    'notTrack': notTrack,
  };

  static Run fromJson(Map<String, dynamic> j) {
    double d(String k) => (j[k] as num? ?? 0).toDouble();
    int? i(String k) => (j[k] as num?)?.toInt();
    List<double> ds(String k) => [for (final v in j[k] as List? ?? []) (v as num).toDouble()];
    final o = j['oval'] as List, w = j['win'] as List?;
    final r = Run(j['lane'] as int, j['t0'] as int, dir: i('defDir') ?? 1)
      ..pauses.addAll([
        for (final p in j['pauses'] as List) [(p[0] as num).toInt(), (p[1] as num).toInt()],
      ])
      ..recordFixes = true
      ..fixLogFromStart = j['fixLogFromStart'] == true
      ..fixLogDropped = i('fixLogDropped') ?? 0
      ..fixLogSeed = (j['fixLogSeed'] as Map?)?.cast<String, dynamic>()
      ..fixLog.addAll([for (final f in j['fixLog'] as List? ?? []) (f as List).cast<num?>()])
      ..ref = (j['ref'] as Map?)?.map((k, v) => MapEntry(k as String, (v as num).toDouble()))
      ..start = j['start'] == null ? null : Pt.fromJson(j['start'])
      ..seenT = i('seenT') ?? 0
      ..prevT = i('prevT') ?? 0
      ..prevP = j['prevP'] == null ? null : Pt.fromJson(j['prevP'] as List)
      ..cur = j['cur'] == null ? null : Pt.fromJson(j['cur'] as List)
      ..since = d('since')
      ..total = d('total')
      ..trace.addAll([for (final q in j['trace'] as List) q == null ? null : Pt.fromJson(q)])
      ..trace.add(null) // whatever happened while the app was closed is not drawn
      ..laps.addAll([for (final t in j['laps'] as List) (t as num).toInt()])
      ..lapIdx.addAll([for (final t in j['lapIdx'] as List? ?? []) (t as num).toInt()])
      ..traceFrom = i('traceFrom') ?? 0
      ..avg = (j['avg'] as List?)?.map((v) => (v as num).toDouble()).toList()
      ..avgN = i('avgN') ?? 0
      ..avgL = (j['avgL'] as num?)?.toDouble()
      ..stock = (j['stock'] as List?)?.map((v) => (v as num).toDouble()).toList()
      ..stockL = d('stockL')
      ..lapGps.addAll(ds('lapGps'))
      ..lapTop.addAll(ds('lapTop'))
      ..armed = j['armed'] as bool
      ..lastLapT = i('lastLapT')!
      ..lapsFrom = i('lapsFrom') ?? j['t0'] as int
      ..reachedEl = i('reachedEl')
      ..top = d('top')
      ..lapTopNow = d('lapTopNow')
      ..oval = Oval((o[0] as num).toDouble(), (o[1] as num).toDouble())
      ..geo = j['geo'] == null ? null : Geo.fromJson(j['geo'] as List)
      .._stockOnOval()
      ..dir = i('dir')!
      ..sense = j['sense'] as String
      ..uStart = (j['uStart'] as num?)?.toDouble()
      ..sensedAt = i('sensedAt')
      ..anchored = j['anchored'] as bool
      ..notTrack = j['notTrack'] as bool? ?? false
      ..off = j['off'] as bool
      ..offM = d('offM')
      ..corrM = d('corrM')
      ..leaveLapM = d('leaveLapM')
      ..leaveFrac = Frac.fromJson(j['leaveFrac'] as List)
      ..offSpans.addAll([
        for (final s in j['offSpans'] as List) [for (final v in s as List) v as num],
      ])
      ..dec.fromStart = false;
    if (w != null) {
      r.win = Win((w[0] as num).toInt(), (w[1] as num).toDouble())
        ..d = (w[2] as num?)?.toDouble() ?? double.infinity
        ..after = (w[3] as num).toInt()
        ..pts.addAll([for (final p in w[4] as List) (p as List).map((v) => (v as num).toDouble()).toList()]);
    }
    if (j['lapIdx'] == null && r.laps.isNotEmpty) {
      // saved by a version that kept no lap boundaries: the track is averaged from the laps run from here
      r.lapIdx.addAll(List.filled(r.laps.length, r.trace.length));
      r.traceFrom = r.trace.length;
    }
    return r;
  }
}

Pt _toXY(Map<String, double> ref, double lat, double lon) =>
    Pt((lon - ref['lon']!) * _k * _earth * math.cos(ref['lat']! * _k), (lat - ref['lat']!) * _k * _earth);

/// Running time at t, stops left out.
int activeMs(Run r, int t) {
  var ms = t - r.t0;
  for (final p in r.pauses) {
    if (t > p[0]) ms -= math.min(p[1], t) - p[0];
  }
  return math.max(0, ms);
}

/// GPS reads long on a loop: once a lap is measured, the dot goes by what GPS says a lap is.
double gpsLap(Run r) {
  if (r.lapGps.isEmpty) return r.L;
  final s = [...r.lapGps]..sort();
  return math.min(1.6 * r.L, math.max(0.8 * r.L, s[s.length >> 1]));
}

void _closeLap(Run r, int t, double sinceAt, bool measured) {
  r.laps.add(t);
  r.lapIdx.add(r.trace.length);
  r.lastLapT = t;
  if (measured) r.lapGps.add(sinceAt);
  r.lapTop.add(r.lapTopNow);
  r.lapTopNow = 0;
  r.since = math.max(0, r.since - sinceAt);
  r.win = null;
  r.crossT = null;
}

/// The moment you crossed: a straight-line fit of the fixes near the start along your way of travel.
int passTime(Win w) {
  final pts = w.pts, n = pts.length;
  if (n < 4) return w.t;
  final a = pts.first, b = pts.last;
  final ux = b[1] - a[1], uy = b[2] - a[2], len = math.sqrt(ux * ux + uy * uy);
  if (len < 8) return w.t;
  var st = 0.0, ss = 0.0, stt = 0.0, sts = 0.0;
  for (final p in pts) {
    final tt = (p[0] - a[0]) / 1000, s = (p[1] * ux + p[2] * uy) / len;
    st += tt;
    ss += s;
    stt += tt * tt;
    sts += tt * s;
  }
  final v = (n * sts - st * ss) / (n * stt - st * st);
  if (!(v > 0.5)) return w.t;
  final tc = a[0] + (st / n - (ss / n) / v) * 1000;
  return tc >= a[0] && tc <= b[0] ? tc.round() : w.t;
}

void closeWindow(Run r) {
  final w = r.win!;
  r.win = null;
  final t = passTime(w);
  if (t - r.lastLapT < r.L / maxLapMps * 1000) return; // past the cap: not a lap
  _closeLap(r, t, w.since, true);
  r.armed = false;
}

double _median(List<double> v) {
  final s = [...v]..sort();
  return s.length.isOdd ? s[s.length >> 1] : (s[s.length ~/ 2 - 1] + s[s.length ~/ 2]) / 2;
}

double _startR(Run r, double acc) => math.min(0.09 * r.L, math.max(20.0, 2.5 * acc));
double _gate(Run r, double acc) => math.max(0.15 * r.L, _startR(r, acc) + 15);

/// Further from the last good fix than the cap allows (maxMps): a bad fix. Still that far 10 s on, GPS
/// really moved (a stale first fix, a GPS simulator): the jump is lifted over like a gap and never
/// counted as running. If nothing was run yet, the run starts at the new place.
bool _jumped(Run r, Pt p, int t) {
  if (r.prevP == null || p.dist(r.prevP!) / math.max((t - r.prevT) / 1000, 0.2) <= maxMps) return false;
  if (t - r.prevT < 10000) return true;
  _lift(r);
  if (r.laps.isEmpty && !r.off && r.total < 20 && r.odo < 20) {
    r
      ..ref = null
      ..start = null
      ..cur = null
      ..lastFixT = 0
      ..top = 0
      ..lapTopNow = 0
      ..speedNow = 0
      ..traceFrom = 0
      ..lapsFrom = t
      ..oval = Oval.lane(r.lane)
      ..geo = null
      ..dir = r.defDir
      ..sense = 'default'
      ..uStart = null
      ..sensedAt = null
      ..guess = null
      ..anchored = true
      ..tInBand = 0
      ..odoInBand = 0
      ..fracInBand = Frac.zero;
    r.trace.clear();
    r.dec.fromStart = true;
  }
  return false;
}

/// No good fix this long (worse than 30 m, or much worse than the phone's usual) is a gap: when GPS is back you
/// are put back on the track where it finds you, and the gap is filled from the time away (never across the infield).
const int gapMs = 8000;

/// The longest gap filled from the time away (10 min).
const int maxGapMs = 600000;

/// Feed one fix; returns how many laps it completed.
int feed(Run r, Fix fix) {
  final before = r.laps.length;
  _feed(r, fix);
  _keepAvg(r, fix.t);
  return r.laps.length - before;
}

void _feed(Run r, Fix fix) {
  if (r.recordFixes) {
    // Keep rejected readings too, so a replay can try a different cutoff.
    if (r.fixLog.length < 40000) {
      r.fixLog.add(fix.toRecord());
    } else {
      r.fixLogDropped++;
    }
  }
  if (!(fix.acc <= 30)) return;
  // a fix much worse than this phone's usual (over 12 m, and 1.6 times its median) is left out: between good
  // ones you went along the track, and 8 s of nothing else is a gap
  r.accs.add(fix.acc);
  if (r.accs.length > 300) r.accs.removeAt(0);
  if (fix.acc > 12 && fix.acc > 1.6 * _median(r.accs)) return;
  // further than you could have run since the last good fix: not GPS back, and it does not hide a gap
  if (r.ref != null && _jumped(r, _toXY(r.ref!, fix.lat, fix.lon), fix.t)) return;
  final gap = r.seenT != 0 && fix.t - r.seenT >= gapMs;
  r.seenT = fix.t;
  // a gap on a known track is filled from the time away; anywhere else the path carries on as before
  if (gap && r.ref != null && r.prevP != null && _gapFill(r, _toXY(r.ref!, fix.lat, fix.lon), fix.t)) _lift(r);
  final first = r.ref == null;
  r.ref ??= {'lat': fix.lat, 'lon': fix.lon};
  final p = _toXY(r.ref!, fix.lat, fix.lon);
  r.prevP = p;
  r.prevT = fix.t;
  r.start ??= p;
  if (first) _knownTrack(r);
  r.buf.add(p);
  if (r.buf.length > 5) r.buf.removeAt(0);
  final sm = Pt(
    r.buf.map((q) => q.x).reduce((a, b) => a + b) / r.buf.length,
    r.buf.map((q) => q.y).reduce((a, b) => a + b) / r.buf.length,
  );
  r.cur = sm;

  // speed: the chip's Doppler when it trusts it, else smoothed movement; a median of 3 drops spikes
  final doppler = fix.spd != null && fix.spd! >= 0 && (fix.spdAcc == null || fix.spdAcc! <= 1.5);
  final still = fix.spd != null && fix.spd! < 0.6;
  var v = doppler ? fix.spd : null;
  if (v == null && r.lastSm != null && fix.t > r.lastSmT) v = sm.dist(r.lastSm!) / ((fix.t - r.lastSmT) / 1000);
  r.lastSm = sm;
  r.lastSmT = fix.t;
  if (v != null && v < maxMps) {
    r.vbuf.add(v);
    if (r.vbuf.length > 3) r.vbuf.removeAt(0);
    r.speedNow = _median(r.vbuf);
    if (r.vbuf.length == 3) {
      r.top = math.max(r.top, r.speedNow);
      r.lapTopNow = math.max(r.lapTopNow, r.speedNow);
    }
  }

  // the trace averages 2 fixes: 5 cut every bend (a lap 2% short at 14 mph), 1 lets GPS scatter read long
  final lt = r.trace.isEmpty ? null : r.trace.last, q0 = r.buf[math.max(0, r.buf.length - 2)];
  final tp = Pt((q0.x + p.x) / 2, (q0.y + p.y) / 2);
  if (!still && (lt == null || lt.dist(tp) >= 3)) {
    r.trace.add(Pt((tp.x * 10).round() / 10, (tp.y * 10).round() / 10));
    if (r.dec.add(sm)) _sense(r, fix.t);
  }
  if (r.last == null) {
    r.last = sm;
    return;
  }
  _offCheck(r, fix, p, sm);
  final lg = gpsLap(r);
  final counting = !r.off && r.anchored;
  final d = sm.dist(r.last!);
  final dt = r.lastFixT == 0 ? 0.0 : (fix.t - r.lastFixT) / 1000;
  r.lastFixT = fix.t;
  final moved = !still && d >= math.max(6, fix.acc);
  if (moved) r.total += d;
  // distance moved: Doppler speed over time when there is one (a noisy path reads long)
  final step = doppler && dt > 0 && dt <= 5 ? (still ? 0.0 : fix.spd! * dt) : (moved ? d : null);
  if (step != null) r.odo += step;
  if (!counting) {
    if (step != null) {
      r.offM += step;
      r.last = sm;
    }
    return;
  }
  if (moved) {
    r.last = sm;
    final was = r.since;
    r.since += d;
    if (was < lg && r.since >= lg && r.crossT == null) r.crossT = fix.t;
  }
  final ds = p.dist(r.start!), rr = _startR(r, fix.acc), gate = _gate(r, fix.acc);
  if (!r.armed && ds > gate) r.armed = true;
  if (r.armed) {
    // open near the start, close only once clearly past it (one noisy fix must not end the pass)
    if (r.win == null && ds < rr) r.win = Win(fix.t, r.since);
    final w = r.win;
    if (w != null) {
      if (ds < rr + 10) {
        w.pts.add([fix.t.toDouble(), p.x - r.start!.x, p.y - r.start!.y]);
        if (ds < w.d) {
          w.d = ds;
          w.t = fix.t;
          w.since = r.since;
          w.after = 0;
        } else {
          w.after++;
        }
      }
      if ((ds >= rr + 10 && w.after >= 2) || (ds > w.d + 20 && w.after >= 4) || ds > rr + 30) closeWindow(r);
    }
    // the pass by the start was lost to a GPS gap (on a known track, and never past the lap cap)
    final at = r.crossT ?? fix.t;
    if (r.geo != null &&
        r.win == null &&
        ds > gate &&
        r.since > 1.5 * lg &&
        at - r.lastLapT >= r.L / maxLapMps * 1000) {
      _closeLap(r, at, lg, false);
    }
  }
}

/// GPS back after a gap, on the track: you stayed on it. The laps run while it was gone come from the time
/// away at your pace, fitted to where GPS finds you now. Nothing is measured across the infield.
bool _gapFill(Run r, Pt p, int t) {
  if (r.off || !r.anchored || r.geo == null || r.uStart == null || r.cur == null) return false;
  final e = r.geo!.apply(p);
  // back off the track, or across the infield: the off check and the path decide
  if ((r.oval.sd(e.x, e.y) - avgAt(r.avg, r.oval.uOf(e.x, e.y))).abs() > 30) return false;
  if (r.win != null) {
    // by the start when GPS went: a pass already made counts now; one still to come counts below
    if (_uNow(r) < 0.5) {
      closeWindow(r);
    } else {
      r.win = null;
    }
  }
  var v0 = _uNow(r);
  if (!r.armed && v0 > 0.5) v0 = 0; // still at the start (as the dot has it), not about to lap
  final v1 = (((r.oval.uOf(e.x, e.y) - r.uStart!) * r.dir) % 1 + 1) % 1;
  // shares of the line run, which a square end makes uneven against the oval's own u
  final u0 = _alongLine(r, v0), u1 = _alongLine(r, v1);
  final du = ((u1 - u0) % 1 + 1) % 1, away = activeMs(r, t) - activeMs(r, r.prevT);
  if (away <= 0) return false;
  if (away > maxGapMs) {
    // too long to say what you did (the app was closed, and opened again much later): no laps from it, and the
    // time away is a stop, so no lap's time or the pace takes it in
    r
      ..pauses.add([r.prevT, t])
      ..since = u1 * gpsLap(r)
      ..crossT = null
      ..armed = v1 > 0.5 || p.dist(r.start!) > _gate(r, 10);
    return true;
  }
  final laps = lapTimes(r, r.prevT), k0 = math.min(4, laps.length), s = stats(r, r.prevT, Frac(u0, u0));
  final double? msPerLap = k0 > 0
      ? laps.skip(laps.length - k0).fold(0, (a, b) => a + b) / k0
      : (s.metres >= 100 ? s.el * r.L / s.metres : null);
  var k = msPerLap == null ? 0 : math.max(0, (away / msPerLap - du).round());
  while (k > 0 && (k + du) * r.L / (away / 1000) > maxLapMps) {
    k--;
  }
  // still faster than a world record with no whole lap added: GPS came back a little behind, not a lap ahead
  final back = du * r.L / (away / 1000) > maxLapMps && k == 0;
  final go = k + du, n = back ? 0 : (u0 + go).floor();
  for (var i = 1; i <= n; i++) {
    final at = r.prevT + ((i - u0) / go * (t - r.prevT)).round();
    if (at - r.lastLapT >= r.L / maxLapMps * 1000) _closeLap(r, at, gpsLap(r), false); // never past the lap cap
  }
  r
    ..since = u1 * gpsLap(r)
    ..crossT = null
    ..armed = v1 > 0.5 || p.dist(r.start!) > _gate(r, 10); // coming up to the start: the next pass counts
  return true;
}

/* ---------- the track: assumed, sensed, refined ---------- */

/// The oval of a kept track in your lane.
Oval trackOval(Map<String, dynamic>? t, int lane) => t == null || (t['std'] as bool? ?? true)
    ? Oval.lane(lane)
    : Oval((t['rk'] as num).toDouble() + laneRadius(lane) - kerbRadius, (t['st'] as num).toDouble());

Pt _centreOf(Run r, Map<String, dynamic> t) =>
    _toXY(r.ref!, (t['lat'] as num).toDouble(), (t['lon'] as num).toDouble());

/// A track seen before, within 200 m of where you start.
void _knownTrack(Run r) {
  Map<String, dynamic>? best;
  var bd = 200.0;
  for (final t in r.tracks) {
    final d = _centreOf(r, t).dist(r.start!);
    if (d < bd) {
      bd = d;
      best = t;
    }
  }
  if (best == null) return;
  // Only the relevant seed leaves the device; never export the full list of saved tracks.
  if (r.recordFixes) r.fixLogSeed ??= Map.of(best);
  final c = _centreOf(r, best);
  r.oval = trackOval(best, r.lane);
  final a = best['avg'] as List?;
  if (!(best['std'] as bool? ?? true) && a != null && a.length == avgBins) {
    // its line and its lap, not just the oval under them (a square end's oval is 25 m short of the lap)
    r
      ..stock = [for (final v in a) (v as num).toDouble()]
      ..stockL = keptLap(best, r.lane)
      ..avgL = r.stockL
      .._stockOnOval();
  }
  r.geo = Geo.centred((best['a'] as num).toDouble(), c.x, c.y);
  r.dir = (best['dir'] as num? ?? r.dir).toInt();
  r.sense = 'saved';
  _placeStart(r);
}

/// Put the start on the oval, turned so the start is on the near (bottom) side. Kept: a run already
/// counting laps from its start keeps it, however far a noisy first fix sits from a refitted oval.
void _placeStart(Run r, {bool kept = false}) {
  var e = r.geo!.apply(r.start!);
  if (kept || r.oval.sd(e.x, e.y).abs() <= 15) {
    if (e.x < 0) {
      r.geo = r.geo!.flipped();
      e = r.geo!.apply(r.start!);
    }
    r.uStart = r.oval.uOf(e.x, e.y);
    r.anchored = true;
  } else {
    if (r.geo!.apply(r.cur ?? r.start!).x < 0) r.geo = r.geo!.flipped();
    r.uStart = null;
    r.anchored = false;
  }
}

double _gapM(Oval o, double a, double b) {
  final d = ((a - b) % 1 + 1) % 1;
  return math.min(d, 1 - d) * o.perim;
}

/// Sure enough to redraw: a close fit no other place or direction comes near, after a real bend. A kind of
/// track with square ends, slid along itself, looks much the same, so another place may come nearer (it has
/// already had to go round a whole end; laps are timed at the start, wherever it is drawn).
bool sureFit(Reg g, {required bool fromStart}) =>
    g.rms <= 4.5 &&
    g.worst <= 12 && // a street corner is sharper than any bend
    g.altDir >= 1.6 * g.rms + 1.5 &&
    g.altPhase >= (g.off == null ? 1.6 * g.rms + 1.5 : 1.2 * g.rms + 1) &&
    g.turned >= (fromStart ? 120 : 150) * math.pi / 180;

void _sense(Run r, int t) {
  final d = r.dec;
  switch (r.sense) {
    case 'refined':
      if (r.laps.length != r.refinedAt && r.laps.length <= 4) _refine(r, t);
    case 'saved':
      // a track seen before: check it is this one, and which way you go round it today
      if (!r.anchored || d.s.isEmpty) return;
      var i0 = d.from(160);
      while (i0 < d.s.length - 1 && d.s[i0] < r.anchorS) {
        i0++;
      }
      if (d.s.last - d.s[i0] < 40) return;
      var offBy = 0.0, du = 0.0;
      for (var i = i0; i < d.p.length; i++) {
        final e = r.geo!.apply(d.p[i]);
        offBy += (r.oval.sd(e.x, e.y) - avgAt(r.stockLine, r.oval.uOf(e.x, e.y))).abs();
        if (i > i0) {
          final e0 = r.geo!.apply(d.p[i - 1]);
          final x = r.oval.uOf(e.x, e.y) - r.oval.uOf(e0.x, e0.y);
          du += x - x.roundToDouble();
        }
      }
      if (offBy / (d.p.length - i0) > 12) {
        // not that track after all
        r
          ..sense = 'default'
          ..geo = null
          ..oval = Oval.lane(r.lane)
          ..uStart = null
          ..anchored = true
          ..dir = r.defDir;
        return;
      }
      if ((du * r.oval.perim).abs() < 30) return;
      final way = du >= 0 ? 1 : -1;
      if (way != r.dir) {
        r.dir = way;
        r.sensedAt = t;
      }
      r.sense = 'sensed';
      r.senseS = d.s.last;
    case 'default':
      if (!r.off && r.laps.isEmpty) {
        final w = _turning(d);
        if (w != 0 && w != r.dir) {
          r.dir = w;
          r.sensedAt = t;
        }
      }
      if (d.s.isEmpty || d.s.last < 70 || r.notTrack) return;
      if (r.off) {
        _joinLoop(r, t);
        if (r.geo != null) return;
      }
      final (:sure, :best) = _register(r);
      final g = sure;
      if (g != null && sureFit(g, fromStart: d.fromStart && d.from(320) == 0) && (!r.off || g.rms <= 3.5)) {
        _adopt(r, g, t);
      } else {
        if (best != null && !r.off && t - r.triedT >= 5000) _guess(r, best, t);
        if ((r.laps.isNotEmpty || d.s.last >= 0.7 * r.L) && d.s.last - r.triedS >= (r.laps.isEmpty ? 20 : 60)) {
          r.triedS = d.s.last;
          _fitLoop(r, t); // no clean bend to go by: fit the whole loop
        }
      }
    case 'sensed':
      if (r.laps.isNotEmpty) {
        if (r.laps.length != r.refinedAt) _refine(r, t); // once a lap: a fit over the whole path is not cheap
      } else if (t - r.triedT >= 5000 && d.s.last - r.senseS <= 2 * r.oval.perim) {
        // lap 1, every 5 s
        r.triedT = t;
        if (d.s.last - r.senseS >= 0.85 * r.oval.perim) {
          _refine(r, t);
        } else if (d.s.last >= 0.7 * math.min(r.oval.perim, Oval.lane(r.lane).perim)) {
          // most of the loop is in: a whole-loop fit that matches it clearly better replaces the first
          _refine(r, t, beat: true);
        } else if (!r.off) {
          // until the whole loop is in, a surer fit that disagrees replaces the first
          final g = _register(r).sure;
          if (g != null &&
              sureFit(g, fromStart: false) &&
              g.rms < 0.8 * fitRms(d.p.sublist(d.from(320)), r.oval, r.geo!, off: r.stockLine)) {
            _adopt(r, g, t);
          }
        }
      }
  }
}

/// The last 320 m of path laid onto the kinds of track (stocks), in your lane: a standard one unless
/// another fits clearly better, and an oval of any size if none does. Another kind is only drawn until your
/// path has gone round a whole end (a tight bend fits a short stretch of any corner).
({Reg? sure, Reg? best}) _register(Run r) {
  final d = r.dec, i0 = d.from(320);
  final pts = d.p.sublist(i0), s = d.s.sublist(i0), base = Oval.lane(r.lane);
  final g = register(pts, s, base, scales: const [1.0]);
  if (g == null) return (sure: null, best: null);
  var best = g;
  for (final k in stocks.skip(1)) {
    final l = stockLine(k, r.lane), h = register(pts, s, l.o, scales: const [1.0], off: l.off);
    if (h != null && h.rms < 0.8 * g.rms && h.rms < best.rms) best = h;
  }
  // another kind fits clearly better but is not sure yet: wait for it (a standard track would be worse)
  final sure = identical(best, g) || _bent(pts) >= 160 * math.pi / 180 ? best : null;
  if (sure == null || sure.rms <= 4) return (sure: sure, best: best);
  final any = register(pts, s, base);
  return any != null && any.rms < 0.5 * sure.rms ? (sure: any, best: any) : (sure: sure, best: best);
}

/// How far the path turns, start to end (radians): the turns between 16 m chords, added up.
double _bent(List<Pt> p) {
  var a = 0.0;
  double? h0;
  for (var i = 2; i < p.length; i++) {
    final h = math.atan2(p[i].y - p[i - 2].y, p[i].x - p[i - 2].x);
    if (h0 != null) a += ((h - h0 + 3 * math.pi) % (2 * math.pi)) - math.pi;
    h0 = h;
  }
  return a.abs();
}

final _flat = List<double>.filled(avgBins, 0);

/// Not sure yet, every 5 s: the kind of track your path fits best so far, drawn faint (the way round
/// must agree, and a bend must be in it).
void _guess(Run r, Reg g, int t) {
  r.triedT = t;
  if (g.rms > 6 || g.turned < math.pi / 4 || g.dir != r.dir || r.start == null) return;
  var geo = g.geo;
  if (geo.apply(r.start!).x < 0) geo = geo.flipped(); // the start on the near side, as a sure fit puts it
  r.guess = (oval: g.oval, geo: geo, off: g.off ?? _flat);
}

void _adopt(Run r, Reg g, int t) {
  final wasDir = r.dir, wasU = r.uStart ?? r.oval.uFinish;
  final kept = r.sense == 'sensed' && r.anchored; // a surer fit keeps a start already on the track
  r.oval = g.oval;
  r.geo = g.geo;
  r.dir = g.dir;
  r.sense = 'sensed';
  r.senseS = r.dec.s.last;
  r.stock = g.scale == 1 ? (g.off ?? _flat) : null;
  r.stockL = g.len;
  r._stockOnOval();
  _placeStart(r, kept: kept);
  if (r.dir != wasDir || !r.oval.standard || r.uStart == null || _gapM(r.oval, r.uStart!, wasU) > 25) r.sensedAt = t;
}

/// The trace, one point per 4 m patch (time spent in one place can't outweigh the track), near the oval.
List<Pt> _patches(Run r, {Geo? g, double near = 20, int from = 0}) {
  final seen = <int>{};
  return [
    for (final q in r.trace.skip(from).whereType<Pt>())
      if (seen.add(((q.x / 4).floor() * 100003) ^ (q.y / 4).floor()) &&
          (g == null ||
              () {
                final e = g.apply(q);
                return r.oval.sd(e.x, e.y).abs() <= near;
              }()))
        q,
  ];
}

/// Track-sized: bends of 15 to 60 m, straights up to 160 m. A refit never turns such a track into a park.
bool _trackShape(Oval o) => o.r >= 15 && o.r <= 60 && o.st <= 160;

bool _standardShape(Oval o) =>
    (o.st - straight).abs() < 15 && o.r > kerbRadius - 3 && o.r < kerbRadius + trackWidth + 3;

/// How much of the oval the points go round (0..1).
double _coverage(List<Pt> q, Oval o, Geo g) {
  final bins = List.filled(36, false);
  for (final p in q) {
    final e = g.apply(p);
    if (o.sd(e.x, e.y).abs() < 8) bins[(o.uOf(e.x, e.y) * 36).floor() % 36] = true;
  }
  return bins.where((b) => b).length / 36;
}

/// A whole-loop fit: snap to the standard track if it is one, else keep the shape found.
void _take(Run r, ({Geo geo, Oval oval, double rms}) f, List<Pt> q) {
  final std = _standardShape(f.oval);
  r.oval = std ? Oval.lane(r.lane) : f.oval;
  r.geo = std ? icp(q, r.oval, f.geo) : f.geo;
  r.sense = 'refined';
  r.refinedAt = r.laps.length;
}

/// The oval along the long axis of the points.
Geo? _pcaGeo(List<Pt> q) {
  if (q.length < 20) return null;
  final a = longAxis(q);
  return Geo.centred(a.angle + math.pi / 2, a.x, a.y);
}

/// A lap or more of path: fit the whole loop, and decide whether it is a standard track.
void _refine(Run r, int t, {bool beat = false}) {
  final q = _patches(r, g: r.geo, near: 45);
  if (!beat) r.refinedAt = r.laps.length;
  var f = fitShape(q, r.geo!, r.oval);
  final h = _pcaGeo(q);
  if (h != null) {
    final f2 = fitShape(q, h, Oval.lane(r.lane));
    if (f2 != null && (f == null || f2.rms < f.rms)) f = f2;
  }
  final line = r.stockLine;
  // a kind of track your path fits stays unless an oval fits clearly better; part of a lap must go most of the way round
  if (f == null ||
      f.rms > 7 ||
      (_trackShape(r.oval) && !_trackShape(f.oval)) ||
      ((beat || line != null) && f.rms >= 0.8 * fitRms(q, r.oval, r.geo!, off: line)) ||
      (beat && _coverage(q, f.oval, f.geo) < 0.6)) {
    if (!beat && line != null && q.length >= 20) {
      // the kind of track stays, settled onto the whole loop: a standard track unless it still fits clearly better
      final std = Oval.lane(r.lane), gs = icp(q, std, r.geo!), gl = icp(q, r.oval, r.geo!, off: line);
      final toStd = !r.oval.standard && fitRms(q, r.oval, gl, off: line) > 0.8 * fitRms(q, std, gs);
      r
        ..oval = toStd ? std : r.oval
        ..geo = toStd ? gs : gl
        ..stock = toStd ? _flat : r.stock
        ..stockL = toStd ? std.perim : r.stockL
        ..sense = 'refined'
        .._stockOnOval();
      if (r.anchored) _placeStart(r, kept: true);
      if (toStd) r.sensedAt = t;
    }
    return;
  }
  final wasStd = r.oval.standard;
  _take(r, f, q);
  if (r.anchored) _placeStart(r, kept: true);
  if (wasStd != r.oval.standard) r.sensedAt = t;
}

/// No clean bend to go by (GPS too rough, or a loop no track is the shape of): fit the whole loop from its
/// long axis. A loop of any size is a track.
void _fitLoop(Run r, int t) {
  final q = _patches(r, from: math.max(0, r.trace.length - 1200)); // the last 3.6 km or more: bounded work
  if (q.length < 40) return;
  var f = fitShape(q, _pcaGeo(q)!, Oval.lane(r.lane));
  final any = _fitAny(q);
  if (any != null && (f == null || any.rms < f.rms)) f = any;
  // in lap 1 most of a loop is enough for a first outline; it is refit as the loop closes
  if (f == null || f.rms > 5 || _coverage(q, f.oval, f.geo) < (r.laps.isEmpty ? 0.6 : 0.85)) return;
  final wasDir = r.dir;
  _take(r, f, q);
  r.dir = loopDir(r.trace.whereType<Pt>().toList());
  _placeStart(r);
  if (r.dir != wasDir || !r.oval.standard || r.uStart == null || _gapM(r.oval, r.uStart!, r.oval.uFinish) > 25) {
    r.sensedAt = t;
  }
}

/// An oval of any size on a loop's points: from its long axis, as wide and as long as the loop.
({Geo geo, Oval oval, double rms})? _fitAny(List<Pt> q) {
  final g = _pcaGeo(q);
  if (g == null) return null;
  var w = 0.0, l = 0.0;
  for (final p in q) {
    final e = g.apply(p);
    w = math.max(w, e.x.abs());
    l = math.max(l, e.y.abs());
  }
  return fitShape(q, g, Oval(math.max(15.0, w), math.max(0.0, 2 * (l - w))));
}

/// Off the track, round a loop and back to where it began (up to 2 miles round, not out and back on one
/// road): that loop is the track. You join it from here, so laps count from the next pass.
void _joinLoop(Run r, int t) {
  final d = r.dec, last = d.p.last;
  for (var i = d.p.length - 2; i >= 0 && d.s.last - d.s[i] <= 3200; i--) {
    if (d.s.last - d.s[i] < 200 || d.p[i].dist(last) > 25) continue;
    final q = d.p.sublist(i), per = d.s.last - d.s[i];
    var a = 0.0; // twice the signed area, about the loop's first point (so the closing edge adds nothing)
    for (var k = 1; k < q.length; k++) {
      final x0 = q[k - 1].x - q[0].x, y0 = q[k - 1].y - q[0].y, x1 = q[k].x - q[0].x, y1 = q[k].y - q[0].y;
      a += x0 * y1 - x1 * y0;
    }
    if (2 * math.pi * a.abs() / (per * per) < 0.2) continue; // as round as a loop: 4πA/P², area a/2
    final f = _fitAny(q);
    if (f == null) return;
    r
      ..oval = f.oval
      ..geo = f.geo
      ..dir = a >= 0 ? 1 : -1
      ..sense = 'refined'
      ..refinedAt = r.laps.length
      ..start = last
      ..uStart = null
      ..anchored = false
      ..joinN = 0
      ..sensedAt = t;
    return;
  }
}

/// Which way the path bends: 1 left (counter-clockwise), -1 right, 0 not clearly. A track bends one way
/// only, so a clear bend tells the way round before the track is known: the last 60 m of path, twice over
/// (to the last point and the one before), bowing 7 m or more off the straight line between its ends.
int _turning(Dec d) {
  int at(int end) {
    if (end < 4 || d.s[end] < 50) return 0;
    var i0 = end;
    while (i0 > 0 && d.s[end] - d.s[i0 - 1] <= 60) {
      i0--;
    }
    final a = d.p[i0], b = d.p[end], len = a.dist(b);
    if (end - i0 < 4 || len < 30) return 0;
    var bow = 0.0;
    for (var i = i0 + 1; i < end; i++) {
      final q = d.p[i], c = ((b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x)) / len;
      if (c.abs() > bow.abs()) bow = c;
    }
    return bow.abs() < 7 ? 0 : (bow < 0 ? 1 : -1); // bending left leaves the path right of the line
  }

  final n = d.p.length, w = at(n - 1);
  return w != 0 && at(n - 2) == w ? w : 0;
}

/* ---------- the track drawn: the average of your laps ---------- */

/// Redrawn when a lap is done or the oval moves; during lap 1, every 5 s.
void _keepAvg(Run r, int t) {
  final key = (r.geo, r.oval, r.lapIdx.length, r.traceFrom);
  if (key == r.avgOf && (r.lapIdx.isNotEmpty || t - r.avgT < 5000)) return;
  r
    ..avgOf = key
    ..avgT = t;
  _average(r);
}

/// The track as the median of your completed laps, bin by bin round the oval. A fix more than 8 m from
/// that line is left out, and so is a lap three times as scattered as the typical one. Until lap 1 is
/// done it is a first guess from the path so far: the far side mirrors the near one (a track is
/// symmetric), else it is the oval.
void _average(Run r) {
  r
    ..avg = null
    ..avgN = 0
    ..avgL = null;
  final g = r.geo, o = r.oval;
  if (g == null) return;
  final done = r.lapIdx.length;
  // lap 1: the oval may be a standard track's put on your first bend, so the line follows you further from it
  final near = done == 0 ? math.max(60.0, 0.5 * o.r) : math.max(20.0, 0.5 * o.r);
  final spans = done == 0
      ? [(0, r.trace.length)]
      : [for (var i = 0; i < done; i++) (i == 0 ? r.traceFrom : r.lapIdx[i - 1], r.lapIdx[i])];
  final lap = <int>[], bin = <int>[], off = <double>[];
  for (final (k, (a, b)) in spans.indexed) {
    for (var i = math.max(0, a); i < math.min(b, r.trace.length); i++) {
      final q = r.trace[i];
      if (q == null) continue;
      final e = g.apply(q), d = o.sd(e.x, e.y);
      if (d.abs() > near) continue;
      lap.add(k);
      bin.add((o.uOf(e.x, e.y) * avgBins).floor() % avgBins);
      off.add(d);
    }
  }
  final keep = List.filled(off.length, true);
  final stock = done == 0 ? r.stockLine : null;
  if (stock != null) {
    // lap 1 on a kind of track your path fits: its line, moved to your path where they part by more than GPS error
    final line = _withStock(stock, bin, off);
    r
      ..avg = line
      // a standard track's lap is its lane's, wherever GPS draws it
      ..avgL = o.standard ? null : (identical(line, stock) ? r.stockL : _lineLen(o, line));
    return;
  }
  final raw = _binned(bin, off, keep, guess: done == 0);
  if (raw == null) return;
  final sq = List.filled(spans.length, 0.0), cnt = List.filled(spans.length, 0);
  for (var i = 0; i < off.length; i++) {
    final res = off[i] - raw[bin[i]]; // from the bin's own median: a sharp corner is not an outlier
    keep[i] = res.abs() <= 8;
    if (keep[i]) {
      sq[lap[i]] += res * res;
      cnt[lap[i]]++;
    }
  }
  final lapRms = [for (var k = 0; k < spans.length; k++) cnt[k] > 0 ? math.sqrt(sq[k] / cnt[k]) : -1.0];
  final seen = lapRms.where((v) => v >= 0).toList();
  final cut = seen.length >= 3 ? 3 * math.max(0.5, _median(seen)) : double.infinity;
  for (var i = 0; i < off.length; i++) {
    if (lapRms[lap[i]] > cut) keep[i] = false;
  }
  final line = _smooth(_binned(bin, off, keep, guess: done == 0) ?? raw);
  r
    ..avg = line
    ..avgN = done == 0 ? 0 : lapRms.where((v) => v >= 0 && v <= cut).length;
  // the lap along the average, its way from the kind of track (or the oval) smoothed again first: GPS scatter
  // left in the line would read long, and the kind of track's own corners are real
  if (r.avgN > 0 && !o.standard) {
    final base = r.stockLine ?? _flat;
    var res = [for (var b = 0; b < avgBins; b++) line[b] - base[b]];
    for (var k = 0; k < 3; k++) {
      res = _smooth(res);
    }
    r.avgL = _lineLen(o, [for (var b = 0; b < avgBins; b++) base[b] + res[b]]);
  }
}

double _lineLen(Oval o, List<double> a) {
  var len = 0.0;
  Pt? prev;
  for (var b = 0; b <= avgBins; b++) {
    final q = lineAt(o, a, (b % avgBins + 0.5) / avgBins);
    if (prev != null) len += q.dist(prev);
    prev = q;
  }
  return len;
}

/// A kind of track's line, moved toward your path: in each bin, how far your path ran from the line (a
/// median), averaged over 20 m either side and held back where there are few fixes; the first 1 m of it is
/// taken for GPS error. Where you have not been yet, the kind of track's own line.
List<double> _withStock(List<double> stock, List<int> bin, List<double> off) {
  const n = avgBins, w = 6, hold = 3.0, err = 1.0;
  final per = List.generate(n, (_) => <double>[]);
  for (var i = 0; i < off.length; i++) {
    final v = off[i] - stock[bin[i]];
    if (v.abs() <= 30) per[bin[i]].add(v);
  }
  final m = [for (final v in per) v.isEmpty ? null : _median(v)];
  List<double>? out;
  for (var b = 0; b < n; b++) {
    var sw = 0.0, sr = 0.0;
    for (var k = -w; k <= w; k++) {
      final v = m[(b + k) % n];
      if (v == null) continue;
      sw += w + 1 - k.abs();
      sr += (w + 1 - k.abs()) * v;
    }
    final res = sw == 0 ? 0.0 : sr / (sw + hold), mv = res.abs() - err;
    if (mv > 0) (out ??= [...stock])[b] = stock[b] + (res > 0 ? mv : -mv);
  }
  return out ?? stock;
}

/// One bin's GPS scatter should not wiggle the line.
List<double> _smooth(List<double> v) {
  final n = v.length;
  return [
    for (var b = 0; b < n; b++)
      (v[(b - 2) % n] + 2 * v[(b - 1) % n] + 3 * v[b] + 2 * v[(b + 1) % n] + v[(b + 2) % n]) / 9,
  ];
}

List<double>? _binned(List<int> bin, List<double> off, List<bool> keep, {required bool guess}) {
  const n = avgBins;
  final per = List.generate(n, (_) => <double>[]);
  for (var i = 0; i < off.length; i++) {
    if (keep[i]) per[bin[i]].add(off[i]);
  }
  if (per.where((v) => v.isNotEmpty).length < n ~/ 8) return null;
  final m = [for (final v in per) v.isEmpty ? null : _median(v)];
  final out = List<double>.filled(n, 0);
  for (var b = 0; b < n; b++) {
    final v = m[b];
    if (v != null) {
      out[b] = v;
    } else if (guess) {
      out[b] = m[(b + n ~/ 2) % n] ?? 0;
    } else {
      // GPS was gone here: between the nearest bins either side
      var i = 1, j = 1;
      while (m[(b - i) % n] == null) {
        i++;
      }
      while (m[(b + j) % n] == null) {
        j++;
      }
      out[b] = (m[(b - i) % n]! * j + m[(b + j) % n]! * i) / (i + j);
    }
  }
  return out;
}

/// Before the track is known: you started at the finish line, heading into the bend, your way round.
Geo? defaultGeo(Run r) {
  if (r.start == null) return null;
  final far = r.trace.firstWhere((q) => q != null && q.dist(r.start!) >= 15, orElse: () => null);
  if (far == null) return null;
  final o = r.oval, u = o.uFinish, at = o.along(u), tg = o.tangentAt(u);
  final vx = far.x - r.start!.x, vy = -(far.y - r.start!.y);
  final a = math.atan2(tg.y * r.dir, tg.x * r.dir) - math.atan2(vy, vx);
  final c = math.cos(a), s = math.sin(a), fx = r.start!.x, fy = -r.start!.y;
  return Geo(c, s, at.x - (c * fx - s * fy), at.y - (s * fx + c * fy));
}

/// What is drawn: the track once known, else the kind of track your path fits so far, else the assumption.
Geo? drawGeo(Run r) => r.geo ?? r.guess?.geo ?? defaultGeo(r);
Oval drawOval(Run r) => r.geo == null && r.guess != null ? r.guess!.oval : r.oval;
List<double>? drawAvg(Run r) => r.geo == null ? r.guess?.off : r.avg;

double uStartShown(Run r) {
  final g = r.guess;
  if (r.uStart != null || r.geo != null || g == null || r.start == null) return r.uStart ?? r.oval.uFinish;
  final e = g.geo.apply(r.start!);
  return g.oval.uOf(e.x, e.y);
}

/* ---------- off the track ---------- */

/// About 160 m dead straight (155 m end to end, nothing more than 8 m off the line). A track's
/// straights are 84 m. GPS reads a path long, so the window is a little longer than 155 m.
bool straightRun(Dec d) {
  if (d.s.isEmpty || d.s.last < 170) return false;
  final i0 = d.from(170);
  final a = d.p[i0], b = d.p.last, len = a.dist(b);
  if (len < 155) return false;
  for (var i = i0 + 1; i < d.p.length - 1; i++) {
    final q = d.p[i];
    if (((b.x - a.x) * (q.y - a.y) - (b.y - a.y) * (q.x - a.x)).abs() / len > 8) return false;
  }
  return true;
}

/// How far outside the track you are, in metres past its outer edge (0 or less: on it, or inside it).
({double past, double fromLine})? offTrackBy(Run r, Pt sm) {
  final g = r.geo;
  if (g == null) return null;
  final e = g.apply(sm), d = r.oval.sd(e.x, e.y) - avgAt(r.avg, r.oval.uOf(e.x, e.y));
  final rk = r.oval.standard ? kerbRadius : r.oval.r - 0.3;
  final inner = rk - r.oval.r, outer = rk + trackWidth - r.oval.r;
  // inside the track (the infield) is not off it
  return (past: d > outer ? d - outer : (d < inner ? 0.0 : -math.min(d - inner, outer - d)), fromLine: d);
}

/// Off: 160 m dead straight, or past the track's outer edge by 20 m or more (more in rough GPS) for 5 fixes;
/// with no track known yet, 850 m from the start.
void _offCheck(Run r, Fix fix, Pt p, Pt sm) {
  // a big loop, or a track with long straights, can be run dead straight for 160 m
  final line = straightRun(r.dec) && (r.geo == null || (r.L < 500 && r.oval.st < 140));
  final by = offTrackBy(r, sm);
  if (!r.off && by != null && by.past < 5) {
    r.odoInBand = r.odo;
    r.tInBand = fix.t;
    r.fracInBand = fracs(r);
  }
  // until a whole lap is fitted, the far side can be out by 50 m (a round track taken for a standard one)
  final room = r.sense == 'refined' ? math.max(20.0, 2.5 * fix.acc) : math.max(60.0, 3 * fix.acc);
  // no track known yet: a loop up to a mile round never takes you more than 850 m from the start
  final far = r.notTrack || (by != null ? by.past > room : sm.dist(r.start!) > 850);
  if (!r.off) {
    r.farN = far ? r.farN + 1 : 0;
    if (line || (r.farN >= 5 && r.sense != 'sensed')) {
      _goOff(r, fix.t, from: by != null && !line);
    } else if (r.farN >= 5) {
      _unsense(r); // a first guess from one bend that your path left behind was wrong, not you
    }
  } else {
    // back on only onto a known track
    r.backN = !r.notTrack && by != null && by.past < 8 && !line ? r.backN + 1 : 0;
    if (r.backN >= 8) _goOn(r, fix.t, p);
  }
  if (!r.off && !r.anchored && by != null) {
    r.joinN = by.fromLine.abs() < 8 ? r.joinN + 1 : 0;
    if (r.joinN >= 3) _anchor(r, fix.t, p);
  }
}

/// Back to no track known: the run carries on from its start, GPS distance until a track is found.
void _unsense(Run r) {
  r
    ..sense = 'default'
    ..guess = null
    ..geo = null
    ..oval = Oval.lane(r.lane)
    ..uStart = null
    ..anchored = true
    ..farN = 0
    ..triedS = r.dec.s.isEmpty ? 0 : r.dec.s.last;
}

double _uNow(Run r) {
  final e = r.geo!.apply(r.cur!);
  final u = (r.oval.uOf(e.x, e.y) - r.uStart!) * r.dir;
  return ((u % 1) + 1) % 1;
}

void _clearLaps(Run r) {
  r.laps.clear();
  r.lapIdx.clear();
  r.lapGps.clear();
  r.lapTop.clear();
  r.since = 0;
}

void _goOff(Run r, int t, {bool from = false}) {
  // off by distance from the track: you left at the last fix on it, so count from there
  final f = from ? r.fracInBand : fracs(r);
  r.leaveFrac = f;
  r.leaveLapM = (r.laps.length + f.dist) * r.L;
  r.offSpans.add([from && r.tInBand > 0 ? r.tInBand : t, -1, r.offM, r.offM]);
  if (from) r.offM += math.max(0.0, r.odo - r.odoInBand);
  if (r.geo == null) {
    // no track was ever found: the whole distance is the chip's own, from the start
    if (r.notTrack) {
      _clearLaps(r);
      r.leaveFrac = Frac.zero;
      r.leaveLapM = 0;
    }
    r.corrM += r.odo - (r.leaveLapM + r.offM + r.corrM);
  }
  r
    ..off = true
    ..farN = 0
    ..backN = 0
    ..win = null
    ..armed = false
    ..crossT = null;
}

void _goOn(Run r, int t, Pt p) {
  r
    ..off = false
    ..backN = 0
    ..win = null
    ..crossT = null;
  if (r.offSpans.isNotEmpty) {
    r.offSpans.last[1] = t;
    r.offSpans.last[3] = r.offM;
  }
  if (!r.anchored) return; // joining the track for the first time: the anchor takes it from here
  // the distance carries on: you pick up the lap where you joined
  final u = r.geo != null && r.uStart != null ? _alongLine(r, _uNow(r)) : 0.0;
  r.corrM += r.leaveLapM - (r.laps.length + u) * r.L;
  r.since = u * gpsLap(r);
  r.armed = p.dist(r.start!) > _gate(r, 10);
}

/// Joined the track from off it: this is the start line now, and what came before is GPS distance.
void _anchor(Run r, int t, Pt p) {
  r.offM += (r.laps.length + fracs(r).dist) * r.L;
  _clearLaps(r);
  r
    ..start = p
    ..armed = false
    ..win = null
    ..crossT = null
    ..lastLapT = t
    ..lapsFrom = t
    ..traceFrom = r.trace.length
    ..joinN = 0
    ..anchored = true
    ..anchorS = r.dec.s.isEmpty ? 0 : r.dec.s.last;
  _placeStart(r);
  r.sensedAt = t;
}

/// Stopped from a to b, then going again.
void resumeRun(Run r, int a, int b) {
  r.pauses.add([a, b]);
  _lift(r);
}

/// A break in the path: nothing measured across it.
void _lift(Run r) {
  r
    ..prevP = null
    ..buf = []
    ..last = null
    ..win = null
    ..crossT = null
    ..lastSm = null
    ..farN = 0
    ..backN = 0
    ..speedNow = 0; // no speed across the break
  r.vbuf.clear();
  r.dec.clear();
  r.trace.add(null); // lift the pen over the break
}

/// A stop at t: a pass by the start before t still counts, laps after t don't.
void stopAt(Run r, int t) {
  if (r.win != null && r.win!.t <= t) closeWindow(r);
  while (r.laps.isNotEmpty && r.laps.last > t) {
    r.laps.removeLast();
    if (r.lapIdx.length > r.laps.length) r.lapIdx.removeLast();
    if (r.lapTop.length > r.laps.length) r.lapTop.removeLast();
  }
  _keepAvg(r, t); // a lap closed or dropped here changes the average
}

/// Where you are in this lap. Off the track it holds where you left.
Frac fracs(Run r) {
  if (r.off) return r.leaveFrac;
  if (r.geo == null || r.uStart == null || r.cur == null) {
    final v = r.since / gpsLap(r);
    return Frac(math.min(v, 0.995), v); // the dot waits at the line; the distance does not
  }
  var u = _uNow(r);
  if (!r.armed && r.win == null && u > 0.5) u = 0; // still at the start, or just lapped
  // the dot goes by the oval (the drawing does); the distance by the line
  if (r.win != null && u < 0.5) return Frac(u, 1 + _alongLine(r, u)); // crossed; the lap counts in a moment
  return Frac(u, _alongLine(r, u));
}

/// u (round the oval from the start, your way) as a share of the line drawn: a square end is not a semicircle,
/// so the oval's u runs faster or slower than you along it. The share at each bin is kept until the line changes.
double _alongLine(Run r, double u) {
  final a = r.avg;
  if (a == null || r.uStart == null || u <= 0) return u;
  if (!identical(r.cumOf?.$1, r.oval) || !identical(r.cumOf?.$2, a)) {
    final c = <double>[0];
    var prev = lineAt(r.oval, a, 0);
    for (var b = 1; b <= avgBins; b++) {
      final q = lineAt(r.oval, a, b / avgBins);
      c.add(c.last + q.dist(prev));
      prev = q;
    }
    r
      ..cum = [for (final v in c) v / c.last]
      ..cumOf = (r.oval, a);
  }
  final c = r.cum!;
  double at(double v) {
    final x = (((v % 1) + 1) % 1) * avgBins, i = math.min(x.floor(), avgBins - 1);
    return c[i] + (c[i + 1] - c[i]) * (x - i);
  }

  final s = (((at(r.uStart! + u * r.dir) - at(r.uStart!)) * r.dir) % 1 + 1) % 1;
  return u > 0.5 && s < 0.01 ? 1.0 : s; // a hair short of the line wraps to 0: it is the end of the lap
}

class Stats {
  final int n, el; // n: laps, or lap equivalents of the distance once any of it was off the track
  final double show, dist, metres;
  final double? avgLap, mph, topMph;
  const Stats(this.n, this.el, this.show, this.dist, this.metres, this.avgLap, this.mph, this.topMph);
}

Stats stats(Run r, int t, Frac f) {
  final nGeo = r.laps.where((x) => x <= t).length, el = activeMs(r, t);
  final ff = nGeo == r.laps.length ? f : Frac.zero;
  final metres = math.max(0.0, (nGeo + ff.dist) * r.L + r.offM + r.corrM);
  final pure = r.offM == 0 && r.corrM == 0; // every metre was on the track
  return Stats(
    pure ? nGeo : (metres / r.L + 1e-9).floor(),
    el,
    ff.show,
    ff.dist,
    metres,
    pure
        ? (nGeo > 0 ? (activeMs(r, r.laps[nGeo - 1]) - activeMs(r, r.lapsFrom)) / nGeo : null)
        : (metres >= r.L ? el * r.L / metres : null),
    metres >= 50 && el >= 15000 ? (metres / mile) / (el / 3.6e6) : null,
    r.top > 0 ? r.top * mpsToMph : null,
  );
}

/// Each lap's time, from the end of the one before (the first from when lap 1 began; pauses left out).
List<int> lapTimes(Run r, int t) {
  final out = <int>[];
  var prev = activeMs(r, r.lapsFrom);
  for (final x in r.laps.where((x) => x <= t)) {
    final a = activeMs(r, x);
    out.add(a - prev);
    prev = a;
  }
  return out;
}

/// When you reach [goalM] at the pace of your last four laps, or of all of them under four (of the
/// whole run before the first lap, or once any of it was off the track).
double? finishMs(Run r, Stats s, double goalM, List<int> laps) {
  if (s.metres < 100) return null;
  final k = math.min(4, laps.length), onTrack = r.offM == 0 && r.corrM == 0;
  final msPerM = onTrack && k > 0 ? laps.skip(laps.length - k).fold(0, (a, b) => a + b) / (k * r.L) : s.el / s.metres;
  return s.el + math.max(0.0, goalM - s.metres) * msPerM;
}

/* ---------- tracks kept between runs ---------- */

/// The track this run found, to know it next time.
Map<String, dynamic>? trackOf(Run r, int now) {
  if (r.geo == null || r.ref == null || r.sense == 'default' || r.sense == 'saved') return null;
  final c = r.geo!.centre, lat0 = r.ref!['lat']!;
  return {
    'lat': lat0 + c.y / _earth / _k,
    'lon': r.ref!['lon']! + c.x / (_earth * math.cos(lat0 * _k)) / _k,
    'a': r.geo!.angle,
    'std': r.oval.standard,
    'st': r.oval.st,
    'rk': r.oval.standard ? kerbRadius : r.oval.r - (laneRadius(r.lane) - kerbRadius),
    'dir': r.dir,
    'u0': r.uStart,
    'used': now,
    'L': r.L,
    'lane': r.lane,
    if (r.avgN > 0) 'avg': _tenths(r.avg!),
  };
}

/// A lap in this lane: the kept track's measured lap, a lane out adding 2π × the lane's width whatever
/// the shape; with no track kept yet, a standard track's.
double keptLap(Map<String, dynamic>? t, int lane) => t == null
    ? laneLength(lane)
    : t['L'] == null || t['lane'] == null
    ? trackOval(t, lane).perim
    : (t['L'] as num) + 2 * math.pi * (laneRadius(lane) - laneRadius((t['lane'] as num).toInt()));

/// Kept tracks with this one added, replacing the same track (centre within 60 m).
List<Map<String, dynamic>> withTrack(List<Map<String, dynamic>> tracks, Map<String, dynamic> t) {
  double d(Map<String, dynamic> a) {
    final dy = ((a['lat'] as num) - (t['lat'] as num)) * _k * _earth;
    final dx = ((a['lon'] as num) - (t['lon'] as num)) * _k * _earth * math.cos((t['lat'] as num) * _k);
    return math.sqrt(dx * dx + dy * dy);
  }

  return [
    t,
    for (final a in tracks)
      if (d(a) > 60) a,
  ].take(20).toList();
}

/* ---------- history ---------- */

List<double> _tenths(List<double> v) => [for (final x in v) (x * 10).round() / 10];

Map<String, dynamic> historyEntry(Run r, int t, Frac? frac, String goal) {
  final s = stats(r, t, frac ?? fracs(r)), g = r.geo ?? defaultGeo(r); // never the faint guess
  final route = r.geo == null ? r.offM > 0 || r.laps.isEmpty : r.offM > 0.5 * s.metres;
  final step = math.max(1, (r.trace.whereType<Pt>().length / 400).ceil());
  final pts = <List<double>?>[];
  var i = 0;
  for (final q in r.trace) {
    if (q == null) {
      pts.add(null);
    } else if (i++ % step == 0) {
      final p = route || g == null ? q : g.apply(q);
      pts.add([(p.x * 10).round() / 10, (p.y * 10).round() / 10]);
    }
  }
  final laps = lapTimes(r, t),
      lap0 = laps.isEmpty ? 0 : activeMs(r, r.lapsFrom),
      prev = lap0 + laps.fold(0, (a, b) => a + b);
  return {
    'id': r.t0,
    'lane': r.lane,
    'el': s.el,
    'n': s.n,
    'metres': s.metres.round(),
    'mph': s.mph,
    'top': s.topMph,
    'goal': goal,
    'pts': pts,
    'laps': laps,
    if (lap0 > 0) 'lap0': lap0, // lap 1 began this far into the run (you joined the track then)
    'lapTop': [for (var i = 0; i < laps.length && i < r.lapTop.length; i++) (r.lapTop[i] * mpsToMph * 10).round() / 10],
    'tail': math.max(0, s.el - prev),
    'tailFrac': ((s.dist % 1) * 10).floor() / 10,
    'pauses': [
      for (final p in r.pauses.where((p) => p[0] <= t)) [activeMs(r, p[0]), p[1] - p[0]],
    ],
    'route': route,
    'L': r.L,
    'shape': [r.oval.r, r.oval.st],
    if (r.avg != null) 'avg': _tenths(r.avg!),
    'avgN': r.avgN,
    'dir': r.dir,
    'u0': uStartShown(r),
    'off': [
      for (final o in r.offSpans.where((o) => o[0] <= t))
        [
          activeMs(r, o[0].toInt()),
          (o[1] < 0 ? t : math.min(o[1].toInt(), t)) - o[0].toInt(),
          ((o[1] < 0 ? r.offM : o[3]) - o[2]).round(),
        ],
    ],
  };
}
