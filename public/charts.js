(function (global) {
  'use strict';

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"]/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' }[c];
    });
  }

  function fmt(v) {
    var n = Math.round(Number(v) || 0);
    var s = Math.abs(n).toString().replace(/\B(?=(\d{3})+(?!\d))/g, '\u202F');
    return (n < 0 ? '−' : '') + s;
  }

  function fmtK(v) {
    var n = Number(v) || 0;
    var a = Math.abs(n);
    var s = a >= 1e6 ? (a / 1e6).toFixed(a >= 1e7 ? 0 : 1).replace('.', ',') + ' млн'
      : a >= 1e4 ? Math.round(a / 1000) + ' тыс.'
      : fmt(a);
    return (n < 0 ? '−' : '') + s;
  }

  function pct(v, d) {
    return ((Number(v) || 0) * 100).toFixed(d == null ? 0 : d).replace('.', ',') + '%';
  }

  function niceTicks(mn, mx, n) {
    var span = mx - mn || 1;
    var step = Math.pow(10, Math.floor(Math.log10(span / n)));
    var err = span / n / step;
    if (err >= 7.5) step *= 10;
    else if (err >= 3.5) step *= 5;
    else if (err >= 1.5) step *= 2;
    var t = [];
    var v = Math.floor(mn / step) * step;
    while (v <= mx + step * 0.5) {
      t.push(v);
      v += step;
    }
    return t;
  }

  var chartRegistry = [];

  function resetCharts() {
    chartRegistry = [];
  }

  function lineChart(series, o) {
    o = o || {};
    var W = o.w || 520;
    var H = o.h || 170;
    var pl = 52;
    var pr = o.labels ? 96 : 14;
    var pt = 12;
    var pb = 24;
    var n = Math.max.apply(null, series.map(function (s) { return s.values.length; }).concat([0]));
    if (n < 2) return '<p class="muted small">Пока мало данных — график появится через пару месяцев.</p>';

    var all = [];
    series.forEach(function (s) {
      s.values.forEach(function (v) { if (v != null) all.push(v); });
    });
    if (!all.length) return '<p class="muted small">Нет данных.</p>';

    var mn = Math.min(0, Math.min.apply(null, all));
    var mx = Math.max(0, Math.max.apply(null, all));
    if (mx === mn) mx = mn + 1;
    var ticks = niceTicks(mn, mx, 3);
    mn = Math.min(mn, ticks[0]);
    mx = Math.max(mx, ticks[ticks.length - 1]);

    var X = function (i) { return pl + i / (n - 1) * (W - pl - pr); };
    var Y = function (v) { return pt + (1 - (v - mn) / (mx - mn)) * (H - pt - pb); };
    var f = o.pct ? function (v) { return Math.round(v * 100) + '%'; } : fmtK;

    var svg = '<svg viewBox="0 0 ' + W + ' ' + H + '" width="100%" style="display:block" role="img" aria-label="' + esc(o.aria || 'График') + '">';
    ticks.forEach(function (t) {
      svg += '<line x1="' + pl + '" x2="' + (W - pr) + '" y1="' + Y(t) + '" y2="' + Y(t) + '" stroke="var(--line)" stroke-width="1"' + (t === 0 ? '' : ' stroke-dasharray="2 4"') + '/>';
      svg += '<text x="' + (pl - 6) + '" y="' + (Y(t) + 3) + '" text-anchor="end" font-size="10" fill="var(--muted)">' + f(t) + '</text>';
    });
    var x0 = o.x0 || 1;
    var step = Math.max(1, Math.ceil(n / 6));
    for (var i = 0; i < n; i += step) {
      svg += '<text x="' + X(i) + '" y="' + (H - 6) + '" text-anchor="middle" font-size="10" fill="var(--muted)">М' + (x0 + i) + '</text>';
    }
    var ends = [];
    series.forEach(function (s) {
      var d = '';
      s.values.forEach(function (v, idx) {
        if (v == null) return;
        d += (d ? 'L' : 'M') + X(idx).toFixed(1) + ',' + Y(v).toFixed(1);
      });
      if (!d) return;
      svg += '<path d="' + d + '" fill="none" stroke="' + s.color + '" stroke-width="' + (s.bold ? 3 : 2) + '" stroke-linejoin="round" stroke-linecap="round"/>';
      var li = s.values.length - 1;
      while (li > 0 && s.values[li] == null) li--;
      svg += '<circle cx="' + X(li) + '" cy="' + Y(s.values[li]) + '" r="4" fill="' + s.color + '" stroke="var(--panel)" stroke-width="2"/>';
      ends.push({ y: Y(s.values[li]), s: s });
    });

    if (o.labels) {
      ends.sort(function (a, b) { return a.y - b.y; });
      var last = -99;
      ends.forEach(function (e) {
        var y = Math.max(e.y, last + 13);
        last = y;
        svg += '<text x="' + (W - pr + 8) + '" y="' + (y + 3) + '" font-size="10" fill="var(--text2)">' + esc(e.s.name.slice(0, 12)) + '</text>';
      });
    }

    svg += '<line class="xh" x1="0" x2="0" y1="' + pt + '" y2="' + (H - pb) + '" stroke="var(--muted)" stroke-width="1" visibility="hidden"/>';
    svg += '<rect x="' + pl + '" y="' + pt + '" width="' + (W - pl - pr) + '" height="' + (H - pt - pb) + '" fill="transparent" class="hov"/></svg>';

    var idx = chartRegistry.length;
    chartRegistry.push({ series: series, n: n, W: W, pl: pl, pr: pr, x0: x0, f: f });
    return '<div class="chart" data-chart="' + idx + '">' + svg + '</div>';
  }

  function bindCharts() {
    document.querySelectorAll('[data-chart]').forEach(function (el) {
      var ch = chartRegistry[Number(el.dataset.chart)];
      if (!ch) return;
      var svg = el.querySelector('svg');
      var xh = svg.querySelector('.xh');
      var tip = null;

      function move(ev) {
        if (!ev) return;
        var r = svg.getBoundingClientRect();
        var x = (ev.clientX - r.left) / r.width * ch.W;
        var i = Math.round((x - ch.pl) / (ch.W - ch.pl - ch.pr) * (ch.n - 1));
        i = Math.max(0, Math.min(ch.n - 1, i));
        var px = ch.pl + i / (ch.n - 1) * (ch.W - ch.pl - ch.pr);
        xh.setAttribute('x1', px);
        xh.setAttribute('x2', px);
        xh.setAttribute('visibility', 'visible');
        if (!tip) {
          tip = document.createElement('div');
          tip.className = 'chart-tip';
          el.appendChild(tip);
        }
        var rows = ch.series.filter(function (s) { return s.values[i] != null; }).sort(function (a, b) { return b.values[i] - a.values[i]; });
        tip.innerHTML = '<b>Месяц ' + (ch.x0 + i) + '</b>' + rows.map(function (s) {
          return '<div><span class="dot" style="background:' + s.color + '"></span> ' + esc(s.name) + ': <b class="num">' + ch.f(s.values[i]) + '</b></div>';
        }).join('');
        var left = px / ch.W * r.width + 12;
        if (left > r.width - 175) left = px / ch.W * r.width - 185;
        tip.style.left = Math.max(0, left) + 'px';
        tip.style.top = '6px';
      }

      function out() {
        xh.setAttribute('visibility', 'hidden');
        if (tip) { tip.remove(); tip = null; }
      }

      svg.addEventListener('mousemove', move);
      svg.addEventListener('mouseleave', out);
      svg.addEventListener('touchstart', function (e) { move(e.touches[0]); }, { passive: true });
    });
  }

  function barList(rows, formatFn) {
    var mx = Math.max.apply(null, rows.map(function (r) { return Math.abs(r.v); }).concat([1]));
    return '<div class="stack tight">' + rows.map(function (r) {
      var w = Math.abs(r.v) / mx * 50;
      var valStr = (r.v > 0 ? '+' : '') + (formatFn ? formatFn(r.v) : fmt(r.v));
      return '<div class="drv-row"><span class="small">' + esc(r.n) + '</span><div class="row nowrap" style="gap:8px"><div class="drv-bar grow"><span class="mid"></span><i style="' + (r.v >= 0 ? 'left:50%;background:var(--good)' : 'right:50%;background:var(--bad)') + ';width:' + w.toFixed(1) + '%"></i></div><span class="num xs" style="width:66px;text-align:right">' + valStr + '</span></div></div>';
    }).join('') + '</div>';
  }

  global.PSCharts = {
    esc: esc,
    fmt: fmt,
    fmtK: fmtK,
    pct: pct,
    lineChart: lineChart,
    bindCharts: bindCharts,
    resetCharts: resetCharts,
    barList: barList
  };
})(window);
