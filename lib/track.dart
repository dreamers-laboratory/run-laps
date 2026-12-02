// The oval you run, where it lies on the ground, and fitting a GPS path onto it.
import 'dart:math' as math;
import 'dart:typed_data';

/* ---------- a standard 400 m track (World Athletics), in metres ---------- */
const double straight = 84.39;
const double kerbRadius = 36.5;
const double laneWidth = 1.22;
const double trackWidth = 8 * laneWidth; // kerb to the outer edge of lane 8

/// Radius of the line a lane is measured on: 0.30 m out from the kerb in lane 1,
/// 0.20 m out from the inner lane line in every other lane.
double laneRadius(int lane) => lane <= 1 ? kerbRadius + 0.30 : kerbRadius + 0.20 + laneWidth * (lane - 1);

/// One lap of a lane: lane 1 = 400.00 m, lane 2 = 407.04 m, lane 4 = 422.37 m, lane 8 = 453.03 m.
double laneLength(int lane) => 2 * straight + 2 * math.pi * laneRadius(lane);

class Pt {
  final double x, y;
  const Pt(this.x, this.y);
  double dist(Pt o) => math.sqrt((x - o.x) * (x - o.x) + (y - o.y) * (y - o.y));
  List<double> toJson() => [x, y];
  static Pt fromJson(List<dynamic> j) => Pt((j[0] as num).toDouble(), (j[1] as num).toDouble());
}

/// One lane of a track: two straights of st joined by half circles of radius r. u is the position
/// round it, 0..1, from the foot of the right straight, counter-clockwise (x right, y down; the
/// screen lays it on its side, so the right straight is the bottom one).
class Oval {
  final double r, st, perim;
  Oval(this.r, [this.st = straight]) : perim = 2 * st + 2 * math.pi * r;
  factory Oval.lane(int lane) => Oval(laneRadius(lane));
  double get h => st / 2;

  /// The finish line: the end of the home straight.
  double get uFinish => st / perim;
  bool get standard => (st - straight).abs() < 0.01;

  Pt along(double u) {
    var d = (((u % 1) + 1) % 1) * perim;
    if (d < st) return Pt(r, h - d);
    d -= st;
    if (d < math.pi * r) {
      final a = d / r;
      return Pt(r * math.cos(a), -h - r * math.sin(a));
    }
    d -= math.pi * r;
    if (d < st) return Pt(-r, -h + d);
    d -= st;
    final a = d / r;
    return Pt(-r * math.cos(a), h + r * math.sin(a));
  }

  /// The nearest point on the oval, as u.
  double uOf(double x, double y) {
    if (y <= -h) return (st + r * math.atan2(-h - y, x)) / perim; // -h - y: never -0, which atan2 reads as -π
    if (y >= h) return (2 * st + math.pi * r + r * math.atan2(y - h, -x)) / perim;
    return x >= 0 ? (h - y) / perim : (st + math.pi * r + y + h) / perim;
  }

  /// How far a point is from the line: + outside, − inside.
  double sd(double x, double y) {
    final ay = y.abs();
    if (ay <= h) return x.abs() - r;
    final dy = ay - h;
    return math.sqrt(x * x + dy * dy) - r;
  }

  Pt normalAt(double u) {
    final a = along(u - 0.001), b = along(u + 0.001);
    final tx = b.x - a.x, ty = b.y - a.y, l = math.sqrt(tx * tx + ty * ty);
    return Pt(ty / l, -tx / l);
  }

  /// Which way u counts at u, as a unit vector.
  Pt tangentAt(double u) {
    final a = along(u - 0.0005), b = along(u + 0.0005), l = a.dist(b);
    return Pt((b.x - a.x) / l, (b.y - a.y) / l);
  }

  /// Radians of bend in the stretch that starts at u0 and runs len metres going dir.
  double turned(double u0, int dir, double len) {
    var n = 0;
    for (var m = 0.5; m < len; m += 1) {
      final d = ((((u0 * perim + dir * m) % perim) + perim) % perim);
      if ((d >= st && d < st + math.pi * r) || d >= 2 * st + math.pi * r) n++;
    }
    return n / r;
  }
}

/// Where an oval lies on the ground: local metres (east, north) into the oval's frame.
/// North flips to down, then it turns and shifts; the picture on screen is the ground turned, never mirrored.
class Geo {
  final double c, s, tx, ty;
  const Geo(this.c, this.s, this.tx, this.ty);

  /// The oval centred on (cx, cy) in local metres, turned by a.
  factory Geo.centred(double a, double cx, double cy) {
    final c = math.cos(a), s = math.sin(a);
    return Geo(c, s, -(c * cx + s * cy), -(s * cx - c * cy));
  }

  double get angle => math.atan2(s, c);
  Pt get centre => invert(const Pt(0, 0));
  Pt apply(Pt q) => Pt(c * q.x + s * q.y + tx, s * q.x - c * q.y + ty);
  Pt invert(Pt p) {
    final a = p.x - tx, b = p.y - ty;
    return Pt(c * a + s * b, s * a - c * b);
  }

  /// The same oval the other way up (an oval looks the same turned half round).
  Geo flipped() => Geo(-c, -s, -tx, -ty);
  List<double> toJson() => [c, s, tx, ty];
  static Geo fromJson(List<dynamic> j) =>
      Geo((j[0] as num).toDouble(), (j[1] as num).toDouble(), (j[2] as num).toDouble(), (j[3] as num).toDouble());
}

/// The turn and shift that best lay local points q onto oval-frame points m.
Geo kabsch(List<Pt> q, List<Pt> m, [List<double>? w]) {
  var sw = 0.0, ax = 0.0, ay = 0.0, bx = 0.0, by = 0.0;
  for (var i = 0; i < q.length; i++) {
    final wi = w == null ? 1.0 : w[i];
    sw += wi;
    ax += wi * q[i].x;
    ay -= wi * q[i].y;
    bx += wi * m[i].x;
    by += wi * m[i].y;
  }
  ax /= sw;
  ay /= sw;
  bx /= sw;
  by /= sw;
  var a = 0.0, b = 0.0;
  for (var i = 0; i < q.length; i++) {
    final wi = w == null ? 1.0 : w[i];
    final fx = q[i].x - ax, fy = -q[i].y - ay, mx = m[i].x - bx, my = m[i].y - by;
    a += wi * (fx * mx + fy * my);
    b += wi * (fx * my - fy * mx);
  }
  final th = math.atan2(b, a), c = math.cos(th), s = math.sin(th);
  return Geo(c, s, bx - (c * ax - s * ay), by - (s * ax + c * ay));
}

/// Settle the fit: lay each point on its nearest spot of the line, refit, repeat. Far points count less.
Geo icp(List<Pt> q, Oval o, Geo g, {int iters = 8, double k = 6, List<double>? off}) {
  for (var it = 0; it < iters; it++) {
    final m = <Pt>[], w = <double>[];
    for (final p in q) {
      final e = g.apply(p), c = lineAt(o, off, o.uOf(e.x, e.y)), d = e.dist(c);
      m.add(c);
      w.add(d <= k ? 1 : k / d);
    }
    g = kabsch(q, m, w);
  }
  return g;
}

/// How far the points sit from the line: root mean square of the closest 90%.
double fitRms(List<Pt> q, Oval o, Geo g, {List<double>? off}) {
  final d = [
    for (final p in q)
      () {
        final e = g.apply(p), v = lineSd(o, off, e.x, e.y);
        return v * v;
      }(),
  ]..sort();
  final n = math.max(1, (d.length * 0.9).floor());
  var s = 0.0;
  for (var i = 0; i < n; i++) {
    s += d[i];
  }
  return math.sqrt(s / n);
}

/// Your path laid onto a track: which way you run, where you are, and how sure.
class Reg {
  final Oval oval;
  final Geo geo;
  final int dir; // 1 counter-clockwise, -1 clockwise
  final double scale, rms, altDir, altPhase, turned, worst; // turned: radians of bend; worst: farthest point off (m)
  final List<double>? off; // the line, off the oval (a kind of track that is not an oval)
  final double len; // a lap of the line
  Reg(
    this.oval,
    this.geo,
    this.dir,
    this.scale,
    this.rms,
    this.altDir,
    this.altPhase,
    this.turned,
    this.worst, {
    this.off,
    double? len,
  }) : len = len ?? oval.perim;
}

const _scales = [0.6, 0.75, 0.9, 1.0, 1.15, 1.35];

/// Lay the path (points with the distance run to each) onto the track base (off metres outside it), at
/// every place round it, both ways, and a few track sizes. A path that is only straight fits anywhere on a
/// straight: the bend is what pins it down.
Reg? register(List<Pt> pts, List<double> s, Oval base, {List<double> scales = _scales, List<double>? off}) {
  final n = pts.length;
  if (n < 8) return null;
  final ax = Float64List(n), ay = Float64List(n);
  var cx = 0.0, cy = 0.0;
  for (var i = 0; i < n; i++) {
    ax[i] = pts[i].x;
    ay[i] = -pts[i].y;
    cx += ax[i];
    cy += ay[i];
  }
  cx /= n;
  cy /= n;
  var pp = 0.0;
  for (var i = 0; i < n; i++) {
    ax[i] -= cx;
    ay[i] -= cy;
    pp += ax[i] * ax[i] + ay[i] * ay[i];
  }
  // per scale and direction: the fit at every 2 m round half the line (the other half is the same turned round:
  // every kind of track is)
  final fits = <(double, int, List<double>, int, double)>[]; // scale, dir, rms by place, step, metres per step
  ({double f, int dir, int k, double rms})? best, best1;
  for (final f in scales) {
    final o = Oval(base.r * f, base.st * f), rg = ring(o, _scaled(off, f), 0.5);
    final m = rg.pts.length;
    final tx = Float64List(m), ty = Float64List(m);
    for (var k = 0; k < m; k++) {
      tx[k] = rg.pts[k].x;
      ty[k] = rg.pts[k].y;
    }
    final perK = m / rg.len;
    final idx = Float64List(n);
    for (var i = 0; i < n; i++) {
      idx[i] = (s[i] - s[0]) * perK;
    }
    final step = math.max(1, (2 * perK).round());
    for (final dir in const [1, -1]) {
      final arr = <double>[];
      for (var k0 = 0; k0 < m ~/ 2; k0 += step) {
        var sx = 0.0, sy = 0.0, mm = 0.0, a = 0.0, b = 0.0;
        for (var i = 0; i < n; i++) {
          final k = (k0 + dir * idx[i]).round() % m;
          final mx = tx[k], my = ty[k];
          sx += mx;
          sy += my;
          mm += mx * mx + my * my;
          a += ax[i] * mx + ay[i] * my;
          b += ax[i] * my - ay[i] * mx;
        }
        final r2 = pp + mm - (sx * sx + sy * sy) / n - 2 * math.sqrt(a * a + b * b);
        final rms = math.sqrt(math.max(0, r2) / n);
        arr.add(rms);
        if (best == null || rms < best.rms) best = (f: f, dir: dir, k: k0, rms: rms);
        if (f == 1.0 && (best1 == null || rms < best1.rms)) best1 = (f: f, dir: dir, k: k0, rms: rms);
      }
      fits.add((f, dir, arr, step, step / perK));
    }
  }
  if (best == null) return null;
  // a standard track unless another size fits clearly better
  final pick = (best1 != null && best.rms > 0.7 * best1.rms) ? best1 : best;
  final o = Oval(base.r * pick.f, base.st * pick.f), fo = _scaled(off, pick.f), rg = ring(o, fo, 0.5);
  var altDir = double.infinity, altPhase = double.infinity;
  for (final (f, dir, arr, step, mPer) in fits) {
    if (f != pick.f) continue;
    if (dir != pick.dir) {
      for (final v in arr) {
        altDir = math.min(altDir, v);
      }
      continue;
    }
    final at = pick.k ~/ step;
    for (var j = 0; j < arr.length; j++) {
      final gap = (j - at).abs() * mPer, circ = math.min(gap, rg.len / 2 - gap);
      if (circ > 12) altPhase = math.min(altPhase, arr[j]);
    }
  }
  // the matched points, then settle the fit onto the line itself
  final m = rg.pts.length;
  final model = <Pt>[];
  for (var i = 0; i < n; i++) {
    final k = (pick.k + pick.dir * (s[i] - s[0]) * m / rg.len).round() % m;
    model.add(rg.pts[k]);
  }
  var g = kabsch(pts, model);
  g = icp(pts, o, g, off: fo);
  final u0 = o.uOf(g.apply(pts.first).x, g.apply(pts.first).y);
  var worst = 0.0;
  for (final p in pts) {
    final e = g.apply(p);
    worst = math.max(worst, lineSd(o, fo, e.x, e.y).abs());
  }
  return Reg(
    o,
    g,
    pick.dir,
    pick.f,
    fitRms(pts, o, g, off: fo),
    altDir,
    altPhase,
    o.turned(u0, pick.dir, s[n - 1] - s[0]),
    worst,
    off: fo,
    len: rg.len,
  );
}

List<double>? _scaled(List<double>? off, double f) => off == null || f == 1 ? off : [for (final v in off) v * f];

/// The smallest of a function, by the Nelder–Mead simplex.
List<double> nelderMead(double Function(List<double>) f, List<double> x0, List<double> step, {int iters = 400}) {
  final n = x0.length;
  var pts = <List<double>>[
    [...x0],
    for (var i = 0; i < n; i++) [for (var j = 0; j < n; j++) x0[j] + (i == j ? step[j] : 0)],
  ];
  var vals = [for (final p in pts) f(p)];
  for (var it = 0; it < iters; it++) {
    final order = List.generate(n + 1, (i) => i)..sort((a, b) => vals[a].compareTo(vals[b]));
    pts = [for (final i in order) pts[i]];
    vals = [for (final i in order) vals[i]];
    final c = List<double>.filled(n, 0);
    for (var i = 0; i < n; i++) {
      for (var j = 0; j < n; j++) {
        c[j] += pts[i][j] / n;
      }
    }
    List<double> toward(double t) => [for (var j = 0; j < n; j++) c[j] + t * (pts[n][j] - c[j])];
    final xr = toward(-1), fr = f(xr);
    if (fr < vals[0]) {
      final xe = toward(-2), fe = f(xe);
      pts[n] = fe < fr ? xe : xr;
      vals[n] = math.min(fe, fr);
    } else if (fr < vals[n - 1]) {
      pts[n] = xr;
      vals[n] = fr;
    } else {
      final xc = fr < vals[n] ? toward(-0.5) : toward(0.5), fc = f(xc);
      if (fc < math.min(fr, vals[n])) {
        pts[n] = xc;
        vals[n] = fc;
      } else {
        for (var i = 1; i <= n; i++) {
          pts[i] = [for (var j = 0; j < n; j++) pts[0][j] + 0.5 * (pts[i][j] - pts[0][j])];
          vals[i] = f(pts[i]);
        }
      }
    }
  }
  var b = 0;
  for (var i = 1; i <= n; i++) {
    if (vals[i] < vals[b]) b = i;
  }
  return pts[b];
}

/// A whole lap or more of path, fitted to an oval of any size: where it is, its straight and its radius.
({Geo geo, Oval oval, double rms})? fitShape(List<Pt> q, Geo g0, Oval o0) {
  if (q.length < 20) return null;
  final c0 = g0.centre;
  double cost(List<double> v) {
    if (v[3] < 12 || v[3] > 600 || v[4] < 0 || v[4] > 1200) return 1e18; // up to a loop of 2 miles and more
    final g = Geo.centred(v[0], v[1], v[2]), o = Oval(v[3], v[4]);
    var sum = 0.0;
    for (final p in q) {
      final e = g.apply(p), d = o.sd(e.x, e.y).abs();
      sum += d <= 6 ? d * d : 12 * d - 36;
    }
    return sum / q.length;
  }

  final v = nelderMead(cost, [g0.angle, c0.x, c0.y, o0.r, o0.st], [0.08, 5, 5, 3, 12], iters: 500);
  final g = Geo.centred(v[0], v[1], v[2]), o = Oval(v[3], v[4]);
  return (geo: g, oval: o, rms: fitRms(q, o, g));
}

/// The centre of the points and the direction of their long axis.
({double x, double y, double angle}) longAxis(List<Pt> q) {
  var cx = 0.0, cy = 0.0;
  for (final p in q) {
    cx += p.x;
    cy += p.y;
  }
  cx /= q.length;
  cy /= q.length;
  var sxx = 0.0, syy = 0.0, sxy = 0.0;
  for (final p in q) {
    sxx += (p.x - cx) * (p.x - cx);
    syy += (p.y - cy) * (p.y - cy);
    sxy += (p.x - cx) * (p.y - cy);
  }
  return (x: cx, y: cy, angle: 0.5 * math.atan2(2 * sxy, sxx - syy));
}

/// The direction a loop goes, from its area: 1 counter-clockwise on the ground, -1 clockwise.
int loopDir(List<Pt> q) {
  var a = 0.0;
  for (var i = 1; i < q.length; i++) {
    a += q[i - 1].x * q[i].y - q[i].x * q[i - 1].y;
  }
  return a >= 0 ? 1 : -1;
}

/* ---------- a track's line: an oval, and how far outside it the line runs ---------- */

/// The line round a track is an oval and how far outside it (m) the line runs, at avgBins steps round it.
const int avgBins = 120;

/// How far outside the oval (metres) the line runs at u, between its bins (null: on the oval).
double avgAt(List<double>? a, double u) {
  if (a == null) return 0;
  final n = a.length, x = (((u % 1) + 1) % 1) * n - 0.5, i = x.floor(), f = x - i;
  return a[i % n] * (1 - f) + a[(i + 1) % n] * f;
}

/// The point at u of the line off metres outside the oval.
Pt lineAt(Oval o, List<double>? off, double u) {
  final p = o.along(u);
  if (off == null) return p;
  final n = o.normalAt(u), d = avgAt(off, u);
  return Pt(p.x - n.x * d, p.y - n.y * d); // normalAt points in
}

/// How far a point is from the line: + outside, − inside.
double lineSd(Oval o, List<double>? off, double x, double y) =>
    off == null ? o.sd(x, y) : o.sd(x, y) - avgAt(off, o.uOf(x, y));

/// Points every step metres round the line, and a lap of it.
({List<Pt> pts, double len}) ring(Oval o, List<double>? off, double step) {
  if (off == null) {
    final m = (o.perim / step).floor();
    return (pts: [for (var k = 0; k < m; k++) o.along(k / m)], len: o.perim);
  }
  const n = 2400;
  final fine = [for (var i = 0; i <= n; i++) lineAt(o, off, i / n)], cum = [0.0];
  for (var i = 1; i <= n; i++) {
    cum.add(cum.last + fine[i].dist(fine[i - 1]));
  }
  final len = cum.last, m = (len / step).floor(), pts = <Pt>[];
  var j = 1;
  for (var k = 0; k < m; k++) {
    final d = k * len / m;
    while (cum[j] < d) {
      j++;
    }
    final f = (d - cum[j - 1]) / (cum[j] - cum[j - 1]), a = fine[j - 1], b = fine[j];
    pts.add(Pt(a.x + f * (b.x - a.x), a.y + f * (b.y - a.y)));
  }
  return (pts: pts, len: len);
}

/* ---------- tracks as they are built ---------- */

/// A kind of track, by its kerb: half of it from the foot of a straight, as pieces (metres of straight, 0)
/// or (degrees of bend, radius); the other half is the same turned round.
class Stock {
  final String name;
  final List<(double, double)> half;
  const Stock(this.name, this.half);
}

/// The common kinds. A standard track first: the others must fit clearly better.
const stocks = [
  Stock('standard 400 m', [(straight, 0.0), (180.0, kerbRadius)]),
  // World Athletics double bend: 34.000 m corners, a 51.543 m middle (a 400 m layout, Oregon Tech)
  Stock('400 m, two-radius bends', [(79.996, 0.0), (70.0, 34.0), (40.0, 51.543), (70.0, 34.0)]),
  Stock('400 m, square ends', [(62.0, 0.0), (90.0, 34.0), (30.0, 0.0), (90.0, 34.0)]),
  Stock('440 yards', [(100.584, 0.0), (180.0, 31.716)]),
  Stock('200 m indoor', [(44.983, 0.0), (180.0, 17.205)]), // World Athletics short track: bend centres 44.983 m apart
];

/// The kerb pushed out d metres, as points every 0.5 m, centred, its straights up and down the y axis.
List<Pt> stockPath(Stock k, double d) {
  final pts = <Pt>[const Pt(0, 0)];
  var x = 0.0, y = 0.0, h = math.pi / 2;
  for (var rep = 0; rep < 2; rep++) {
    for (final (a, rad) in k.half) {
      if (rad == 0) {
        final n = math.max(1, (a / 0.5).ceil());
        for (var i = 0; i < n; i++) {
          x += math.cos(h) * a / n;
          y += math.sin(h) * a / n;
          pts.add(Pt(x, y));
        }
      } else {
        final big = rad + d, th = a * math.pi / 180, n = math.max(1, (big * th / 0.5).ceil());
        final cx = x - math.sin(h) * big, cy = y + math.cos(h) * big; // turning left: the centre is on the left
        for (var i = 1; i <= n; i++) {
          final f = h - math.pi / 2 + th * i / n;
          x = cx + big * math.cos(f);
          y = cy + big * math.sin(f);
          pts.add(Pt(x, y));
        }
        h += th;
      }
    }
  }
  var x0 = double.infinity, x1 = -double.infinity, y0 = double.infinity, y1 = -double.infinity;
  for (final p in pts) {
    x0 = math.min(x0, p.x);
    x1 = math.max(x1, p.x);
    y0 = math.min(y0, p.y);
    y1 = math.max(y1, p.y);
  }
  return [for (final p in pts) Pt(p.x - (x0 + x1) / 2, p.y - (y0 + y1) / 2)];
}

final _stockLines = <(Stock, int), ({Oval o, List<double>? off, double len})>{};

/// A kind of track in your lane: an oval, how far outside it the line runs (null: on it), a lap of it.
({Oval o, List<double>? off, double len}) stockLine(Stock k, int lane) => _stockLines.putIfAbsent((k, lane), () {
  final d = laneRadius(lane) - kerbRadius;
  if (k.half.length == 2 && k.half[1].$1 == 180) {
    final o = Oval(k.half[1].$2 + d, k.half[0].$1);
    return (o: o, off: null, len: o.perim);
  }
  final p = stockPath(k, d);
  var w = 0.0, l = 0.0, len = 0.0;
  for (var i = 0; i < p.length; i++) {
    w = math.max(w, p[i].x.abs());
    l = math.max(l, p[i].y.abs());
    if (i > 0) len += p[i].dist(p[i - 1]);
  }
  final o = Oval(w, 2 * (l - w));
  // along each bin's normal, out to where the line crosses it
  final off = [
    for (var b = 0; b < avgBins; b++)
      () {
        final u = (b + 0.5) / avgBins, a = o.along(u), n = o.normalAt(u);
        var lo = -0.9 * w, hi = 40.0;
        for (var it = 0; it < 40; it++) {
          final t = (lo + hi) / 2;
          if (_inside(p, Pt(a.x - n.x * t, a.y - n.y * t))) {
            lo = t;
          } else {
            hi = t;
          }
        }
        return (lo + hi) / 2;
      }(),
  ];
  return (o: o, off: off, len: len);
});

bool _inside(List<Pt> p, Pt q) {
  var c = false;
  for (var i = 0, j = p.length - 1; i < p.length; j = i++) {
    if ((p[i].y > q.y) != (p[j].y > q.y) && q.x < (p[j].x - p[i].x) * (q.y - p[i].y) / (p[j].y - p[i].y) + p[i].x) {
      c = !c;
    }
  }
  return c;
}
