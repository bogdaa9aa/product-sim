(function (global) {
  'use strict';

  var C = global.PSCharts;
  var esc = C.esc;
  var fmt = C.fmt;
  var fmtK = C.fmtK;
  var pct = C.pct;

  var METRIC_ICONS = {
    q: '🛡 Качество',
    u: '✨ Удобство',
    conv: '🎯 Покупки (конверсия)',
    churn: '💚 Удержание',
    arpu: '💎 Средний чек',
    cogs: '📉 Экономия затрат',
    brand: '⭐ Бренд и доверие',
    td: '🧹 Порядок в коде',
    fit: '🧩 Подходит клиентам',
    capx: '⚡ Мощность работы',
    reach: '📣 Охват рекламы'
  };

  function qTip(termKey) {
    return ' <button class="qmark" type="button" data-a="openGlossary" data-k="' + esc(termKey) + '" title="Что это значит?">?</button>';
  }

  function deltaBadge(v, formatFn) {
    if (!v || Math.abs(v) < 0.5) return '<span class="muted small">без изменений</span>';
    var cls = v > 0 ? 'good' : 'bad';
    var sign = v > 0 ? '▲ +' : '▼ ';
    return '<span class="' + cls + ' small">' + sign + (formatFn ? formatFn(v) : fmt(v)) + '</span>';
  }

  function rangeText(card) {
    function f(v) {
      if (['conv', 'churn', 'arpu', 'cogs', 'capx', 'reach'].indexOf(card.m) >= 0) {
        return (v >= 0 ? '+' : '') + Math.round(v * 100) + '%';
      }
      if (card.m === 'fit') return (v >= 0 ? '+' : '') + v.toFixed(2).replace('.', ',');
      if (card.m === 'td') return '−' + Math.round(v);
      return (v >= 0 ? '+' : '') + Math.round(v);
    }
    return f(card.lo) + '…' + f(card.hi);
  }

  function confDots(v) {
    var n = Math.round(v / 20);
    var s = '<span class="conf-dots" title="Точность оценки: ' + v + '%">';
    for (var i = 0; i < 5; i++) s += '<i class="' + (i < n ? 'on' : '') + '"></i>';
    return s + '</span>';
  }

  function calcSpend(meta, g, dec) {
    var p = g.params;
    var s = { ads: 0, research: 0, hire: 0, fire: 0, units: 0, bids: 0, enter: 0, bet: 0, total: 0 };
    meta.channels.forEach(function (ch) { s.ads += (dec.ch && dec.ch[ch.id]) || 0; });
    (dec.research || []).forEach(function (r) { s.research += (meta.research[r.type] || {}).cost || 0; });
    s.hire = (dec.hire || []).length * meta.cfg.hireFee;
    (dec.fire || []).forEach(function (id) {
      var m = g.me.team.find(function (x) { return x.id === id; });
      if (m) s.fire += m.sal * meta.cfg.severanceMonths;
    });
    if (p.t === 'inv') {
      s.units = (dec.buy || 0) * p.unitCost * (1 - g.me.cogsP);
    } else if ((dec.units || 0) > 0) {
      s.units = dec.units * p.unit.fee;
    }
    Object.keys(dec.bids || {}).forEach(function (k) { s.bids += dec.bids[k] || 0; });
    s.enter = dec.enter ? meta.cfg.entryCost : 0;
    s.bet = dec.bet && g.me.bet ? g.me.bet.cost : 0;
    s.total = s.ads + s.research + s.hire + s.fire + s.units + s.bids + s.enter + s.bet;
    return s;
  }

  function calcCapUsage(meta, g, dec) {
    var c = g.me;
    var cap = {};
    var mul = (c.td > meta.cfg.techDebtCap ? 0.85 : 1) * (dec.overtime ? 1.2 : 1);
    Object.keys(meta.roles).forEach(function (r) { cap[r] = 0; });
    c.team.forEach(function (m) {
      var v = 2 + m.skill * 0.6;
      if (m.newbie > 0) v *= 0.5;
      if (m.trait === 'fast') v *= 1.15;
      if (m.trait === 'perf') v *= 0.9;
      v *= 0.7 + 0.3 * m.morale / 100;
      cap[m.role] += v * mul;
    });
    var left = Object.assign({}, cap);
    var need = { dev: 0, des: 0, mkt: 0, an: 0, sup: 0 };
    c.active.forEach(function (a) {
      var f = a.fast ? 0.7 : 1;
      var n = {};
      Object.keys(a.card.r).forEach(function (r) { n[r] = Math.round(a.card.r[r] * f / a.card.dur * 10) / 10; });
      var fits = Object.keys(n).every(function (r) { return (left[r] || 0) + 0.05 >= n[r]; });
      if (fits) Object.keys(n).forEach(function (r) { left[r] -= n[r]; need[r] += n[r]; });
    });
    (dec.research || []).forEach(function (rs) {
      var rdef = meta.research[rs.type];
      if (!rdef) return;
      Object.keys(rdef.r).forEach(function (r) { need[r] += rdef.r[r]; left[r] -= rdef.r[r]; });
    });
    (dec.plan || []).forEach(function (p) {
      var card = c.backlog.find(function (k) { return k.id === p.id; });
      if (!card) return;
      var f = p.fast ? 0.7 : 1;
      Object.keys(card.r).forEach(function (r) {
        var val = Math.round(card.r[r] * f / card.dur * 10) / 10;
        need[r] += val;
        left[r] -= val;
      });
    });
    var errs = [];
    Object.keys(need).forEach(function (r) {
      if (left[r] < -0.05) {
        errs.push(meta.roles[r].n + ': нужно ' + need[r].toFixed(1).replace('.', ',') + ', есть ' + cap[r].toFixed(1).replace('.', ','));
      }
    });
    return { cap: cap, need: need, ok: errs.length === 0, errs: errs };
  }

  // ---------- HOME ----------
  function viewHome(S) {
    var sv = S.savedSession;
    var resume = sv && sv.code ? (
      '<div class="card highlight row between" style="max-width:860px;margin:0 auto 18px">' +
      '<div><div class="label">Незавершённая игра</div><h3 style="margin-top:4px">Комната <span class="mono">' + esc(sv.code) + '</span>' + (sv.name ? ' · ' + esc(sv.name) : '') + '</h3></div>' +
      '<div class="row"><button class="btn primary" data-a="resumeSession">Вернуться в игру →</button><button class="btn sm ghost" data-a="clearSession">Сбросить</button></div>' +
      '</div>'
    ) : '';

    return '<main class="wrap" style="padding-bottom:48px">' +
      '<section class="hero">' +
      '<span class="chip accent">🎓 Интерактивная бизнес-игра</span>' +
      '<h1 style="margin-top:12px">Продукт-<span>Сим</span></h1>' +
      '<p class="hero-sub">Почувствуй себя создателем стартапа! Управляй продуктом, рекламой и деньгами, реагируй на кризисы и обгони конкурентов за 20 минут.</p>' +
      '<div class="how-strip">' +
      '<div class="how-step"><div class="how-num">1</div><div><b>Следи за рынком</b><p class="xs muted">Читай короткие новости и отвечай на ситуации в компании</p></div></div>' +
      '<div class="how-step"><div class="how-num">2</div><div><b>Качай продукт</b><p class="xs muted">Выбирай полезные фичи, ставь цену и запускай рекламу</p></div></div>' +
      '<div class="how-step"><div class="how-num">3</div><div><b>Выиграй гонку</b><p class="xs muted">Смотри, как меняются клиенты и деньги, и обгоняй соперников</p></div></div>' +
      '</div></section>' +
      resume +
      '<section class="grid2" style="max-width:860px;margin:10px auto 0">' +
      '<div class="card stack" style="border-color:rgba(255,180,67,0.45)">' +
      '<div><span class="chip accent">👥 С группой или друзьями</span><h2 style="margin-top:8px">Онлайн-комната</h2><p class="t2 small" style="margin-top:6px">Один создаёт комнату и отправляет ссылку в чат. Остальные открывают ссылку и выбирают свой номер игрока!</p></div>' +
      '<button class="btn primary lg" data-a="goSetup" data-mode="online">Создать комнату →</button>' +
      '<div class="sep"></div>' +
      '<div class="row"><input type="text" id="join-code-input" maxlength="6" placeholder="Код комнаты (напр. K7MP)" style="text-transform:uppercase;flex:1" value="' + esc(S.joinCodeInput || '') + '">' +
      '<button class="btn" data-a="joinByCode">Войти</button></div>' +
      '</div>' +
      '<div class="card stack">' +
      '<div><span class="chip info">🤖 Против умных ботов</span><h2 style="margin-top:8px">Играть одному</h2><p class="t2 small" style="margin-top:6px">Потренируйся против 5 ИИ-конкурентов с разными характерами. Отлично подходит для первого знакомства.</p></div>' +
      '<button class="btn good lg" data-a="quickSolo">Быстрый старт · 20 мин 🚀</button>' +
      '<button class="btn" data-a="goSetup" data-mode="solo">Выбрать сферу и настройки</button>' +
      '</div>' +
      '</section></main>';
  }

  // ---------- SETUP ----------
  function viewSetup(S) {
    var st = S.setup;
    var meta = S.meta;
    var inds = meta.industries;
    var shownInds = st.showAllInds ? inds : inds.filter(function (x) { return x.popular || x.id === st.industryId; });

    var indCards = '<button class="ind-card' + (st.industryId === 'random' ? ' sel' : '') + '" style="--ic:var(--muted)" data-a="setSetup" data-k="industryId" data-v="random">' +
      '<span class="ind-emoji">🎲</span><b>Случайная сфера</b><span class="xs t2">Сюрприз на старте!</span></button>' +
      shownInds.map(function (x) {
        return '<button class="ind-card' + (st.industryId === x.id ? ' sel' : '') + '" style="--ic:' + x.color + '" data-a="setSetup" data-k="industryId" data-v="' + x.id + '">' +
          '<span class="ind-emoji">' + x.e + '</span><b>' + esc(x.n) + '</b><span class="xs t2">' + esc(x.d) + '</span>' +
          '<div class="row" style="gap:4px;margin-top:auto"><span class="chip ' + (x.diff === 'высокая' ? 'warn' : x.diff === 'лёгкая' ? 'good' : '') + '">' + x.diff + '</span></div></button>';
      }).join('');

    var presetsHtml = meta.presets.filter(function (p) { return p.id !== 'p60'; }).map(function (p) {
      return '<button class="opt-btn' + (st.presetId === p.id ? ' chosen' : '') + '" data-a="setSetup" data-k="presetId" data-v="' + p.id + '">' +
        '<b>' + esc(p.n) + '</b><span class="xs t2">' + esc(p.d) + '</span></button>';
    }).join('');

    var onlineControls = st.mode === 'online' ? (
      '<div class="card stack tight"><h3>Сколько игроков в комнате?</h3>' +
      '<div class="row">' + [2, 3, 4, 5, 6, 8].map(function (n) {
        return '<button class="btn sm' + (st.maxPlayers === n ? ' on' : '') + '" data-a="setSetupNum" data-k="maxPlayers" data-v="' + n + '">' + n + ' мест</button>';
      }).join('') + '</div>' +
      '<label class="toggle small" style="margin-top:6px"><input type="checkbox" data-a="toggleSetup" data-k="fillAi" ' + (st.fillAi ? 'checked' : '') + '> Добавить ботов-соперников, чтобы рынок был живым</label>' +
      '<label class="toggle small"><input type="checkbox" data-a="toggleSetup" data-k="timers" ' + (st.timers ? 'checked' : '') + '> Таймер на ход (90 сек, чтобы никто не затягивал)</label>' +
      '</div>'
    ) : (
      '<div class="card stack tight"><h3>Твоя компания</h3>' +
      '<div class="grid2"><label class="field"><span class="label">Название компании</span><input type="text" maxlength="24" data-in="setupName" value="' + esc(st.playerName) + '"></label>' +
      '<label class="field"><span class="label">Название продукта</span><input type="text" maxlength="24" data-in="setupProd" value="' + esc(st.productName) + '"></label></div>' +
      '<div class="label" style="margin-top:6px">Сложность ботов</div>' +
      '<div class="row">' + [['easy', 'Лёгкая'], ['medium', 'Средняя'], ['hard', 'Сложная']].map(function (d) {
        return '<button class="btn sm' + (st.difficulty === d[0] ? ' on' : '') + '" data-a="setSetup" data-k="difficulty" data-v="' + d[0] + '">' + d[1] + '</button>';
      }).join('') + '</div>' +
      '</div>'
    );

    var extraSettings = '<details class="fold"><summary>Дополнительные режимы (сценарии и ментор) <span class="xs muted">необязательно</span></summary>' +
      '<div class="stack">' +
      '<div class="field"><span class="label">Стартовый сценарий</span><div class="row">' +
      '<button class="btn sm' + (!st.scenario ? ' on' : '') + '" data-a="setSetup" data-k="scenario" data-v="">Обычный старт</button>' +
      meta.scenarios.map(function (sc) {
        return '<button class="btn sm' + (st.scenario === sc.id ? ' on' : '') + '" data-a="setSetup" data-k="scenario" data-v="' + sc.id + '" title="' + esc(sc.d) + '">' + esc(sc.n) + '</button>';
      }).join('') + '</div></div>' +
      '<div class="field"><span class="label">Помощник (ментор)</span><div class="row">' +
      meta.mentors.map(function (m) {
        return '<button class="btn sm' + (st.mentor === m.id ? ' on' : '') + '" data-a="setSetup" data-k="mentor" data-v="' + m.id + '">' + m.e + ' ' + esc(m.n) + '</button>';
      }).join('') + '</div></div>' +
      '</div></details>';

    return '<header class="top"><div class="wrap top-inner">' +
      '<button class="btn sm ghost" data-a="goHome">← Назад</button>' +
      '<div class="logo"><div class="logo-mark">П</div>' + (st.mode === 'online' ? 'Новая онлайн-комната' : 'Настройка одиночной игры') + '</div>' +
      '</div></header>' +
      '<main class="wrap" style="padding-block:20px 48px">' +
      '<div class="grid2" style="grid-template-columns:minmax(0,1.35fr) minmax(0,1fr);align-items:start">' +
      '<div class="card stack"><div><h2>1. Выбери сферу бизнеса</h2><p class="small muted">Показаны самые понятные для старта — можно открыть все 15.</p></div>' +
      '<div class="ind-grid">' + indCards + '</div>' +
      '<button class="btn sm ghost" data-a="toggleAllInds">' + (st.showAllInds ? 'Скрыть до популярных (6)' : 'Показать все 15 отраслей ↓') + '</button>' +
      '</div>' +
      '<div class="stack">' +
      '<div class="card stack tight"><h2>2. Длительность игры</h2><div class="opt-list">' + presetsHtml + '</div></div>' +
      onlineControls +
      extraSettings +
      '<button class="btn primary lg" data-a="submitSetup">' + (st.mode === 'online' ? 'Создать комнату и получить ссылку →' : 'Начать игру →') + '</button>' +
      '</div></div></main>';
  }

  // ---------- LOBBY (Окно выбора номера игрока) ----------
  function viewLobby(S) {
    var st = S.room;
    var meta = S.meta;
    var ind = st.settings.industryId === 'random'
      ? { e: '🎲', n: 'Случайная сфера' }
      : (meta.industries.find(function (x) { return x.id === st.settings.industryId; }) || { e: '💻', n: st.settings.industryId });
    var preset = meta.presets.find(function (p) { return p.id === st.settings.presetId; }) || { n: '20 мин' };
    var occupiedCount = st.slots.filter(function (s) { return s.occupied; }).length;
    var shareUrl = window.location.origin + '/?room=' + encodeURIComponent(st.code);

    var slotsHtml = st.slots.map(function (sl) {
      if (sl.occupied) {
        return '<div class="slot-card ' + (sl.isMe ? 'mine' : 'taken') + '">' +
          '<div class="row between"><span class="slot-num">ИГРОК №' + sl.slot + '</span>' +
          (sl.isMe ? '<span class="chip good">Это вы</span>' : '<span class="chip">Занято</span>') + '</div>' +
          '<div><b style="font-size:1.05rem">' + esc(sl.name) + '</b><div class="small t2">Продукт: ' + esc(sl.product) + '</div></div>' +
          (sl.isMe ? '<button class="btn sm ghost" data-a="leaveSlot">Сменить номер</button>' : '') +
          '</div>';
      }

      var picking = S.pickSlot === sl.slot;
      if (picking) {
        return '<div class="slot-card" style="border-color:var(--accent)">' +
          '<div class="row between"><span class="slot-num">ИГРОК №' + sl.slot + '</span><span class="chip accent">Выбор</span></div>' +
          '<label class="field"><span class="label">Название компании</span><div class="row nowrap"><input type="text" id="join-co-name" maxlength="24" value="' + esc(S.joinName) + '"><button class="btn sm" type="button" data-a="rerollNames" title="Придумать другое">🎲</button></div></label>' +
          '<label class="field"><span class="label">Название продукта</span><input type="text" id="join-pr-name" maxlength="24" value="' + esc(S.joinProd) + '"></label>' +
          '<div class="row"><button class="btn primary grow" data-a="confirmSlot" data-slot="' + sl.slot + '">Занять №' + sl.slot + ' ✓</button><button class="btn sm ghost" data-a="cancelPickSlot">Отмена</button></div>' +
          '</div>';
      }

      return '<button class="slot-card free" data-a="pickSlot" data-slot="' + sl.slot + '">' +
        '<div class="row between"><span class="slot-num">ИГРОК №' + sl.slot + '</span><span class="chip info">Свободно</span></div>' +
        '<div class="t2 small" style="margin-top:4px">' + (st.mySlot ? 'Перейти на это место' : 'Нажми, чтобы выбрать этот номер') + '</div>' +
        '</button>';
    }).join('');

    var hostBar = st.isHost ? (
      '<div class="card row between highlight">' +
      '<div><b>Вы создали эту комнату</b><p class="small t2">Когда все выберут свои номера (сейчас: ' + occupiedCount + '), нажимайте Старт!</p></div>' +
      '<button class="btn primary lg" data-a="startOnlineGame" ' + (occupiedCount >= 1 ? '' : 'disabled') + '>Начать игру 🚀</button>' +
      '</div>'
    ) : (
      '<div class="card row between info-box">' +
      '<div><b>' + (st.mySlot ? 'Вы заняли место Игрок №' + st.mySlot + '!' : 'Выберите свободный номер игрока выше') + '</b>' +
      '<p class="small t2">Игра начнётся автоматически, как только создатель комнаты нажмёт «Начать игру».</p></div>' +
      '<span class="chip info">Ждём старта...</span>' +
      '</div>'
    );

    return '<header class="top"><div class="wrap top-inner">' +
      '<button class="btn sm ghost" data-a="exitRoom">← Меню</button>' +
      '<div class="logo"><div class="logo-mark">П</div>Лобби комнаты <span class="mono" style="color:var(--accent)">' + esc(st.code) + '</span></div>' +
      '<div class="grow"></div>' +
      '<span class="chip">' + ind.e + ' ' + esc(ind.n) + '</span>' +
      '<span class="chip">' + esc(preset.n) + '</span>' +
      '</div></header>' +
      '<main class="wrap stack" style="padding-block:20px 48px">' +
      '<div class="room-banner row between">' +
      '<div><div class="label">Код комнаты для входа</div><div class="room-code">' + esc(st.code) + '</div><p class="small t2">Отправь эту ссылку участникам: <code>' + esc(shareUrl) + '</code></p></div>' +
      '<button class="btn primary" data-a="copyRoomLink" data-url="' + esc(shareUrl) + '">📋 Скопировать ссылку</button>' +
      '</div>' +
      '<div><h2>Выберите номер игрока</h2><p class="small t2" style="margin-top:4px">Каждый номер — отдельная компания на общем рынке. Соревнуйтесь с другими участниками' + (st.settings.fillAi ? ' и ботами!' : '!') + '</p></div>' +
      '<div class="slots-grid">' + slotsHtml + '</div>' +
      hostBar +
      '</main>';
  }

  // ---------- TOP BAR IN GAME ----------
  function viewTop(S) {
    var r = S.room;
    var g = r.game;
    var me = g.me;
    var st = g.stage;
    var stageObj = S.meta.stages[st - 1] || {};
    var timeLeftHtml = '';
    if (r.phaseDeadline) {
      var left = Math.max(0, r.phaseDeadline - Math.floor(Date.now() / 1000) + (S.clockOffset || 0));
      var mins = Math.floor(left / 60);
      var secs = String(left % 60).padStart(2, '0');
      timeLeftHtml = '<span class="timer-pill' + (left <= 15 ? ' low' : '') + '" id="live-timer">⏱ ' + mins + ':' + secs + '</span>';
    }

    return '<header class="top"><div class="wrap top-inner">' +
      '<div class="logo"><div class="logo-mark" style="background:' + (me ? me.color : 'var(--accent)') + '">П</div>' +
      '<span>' + esc(me ? me.name : 'Продукт-Сим') + '</span></div>' +
      '<div class="top-stats">' +
      '<span class="stat-pill">📅 <b>' + g.round + '/' + g.totalRounds + '</b> <span class="xs muted">' + esc(g.monthName) + '</span></span>' +
      '<span class="chip info" title="' + esc(stageObj.d || '') + '">Этап ' + st + ': ' + esc(stageObj.n || '') + '</span>' +
      (me ? '<span class="stat-pill">💰 <b class="' + (me.cash < 0 ? 'bad' : '') + '">' + fmt(me.cash) + '</b></span>' : '') +
      (me ? '<span class="stat-pill">👥 <b>' + fmt(me.customersTotal) + '</b></span>' : '') +
      (me ? '<span class="stat-pill">🏆 <b>' + me.rank + '</b><span class="xs muted">/' + g.rivals.length + '</span></span>' : '') +
      '</div>' +
      '<div class="grow"></div>' +
      timeLeftHtml +
      (me ? '<button class="btn sm" data-a="openAnalytics">📊 Аналитика</button>' : '') +
      '<button class="btn sm ghost" data-a="openGlossary" data-k="">❓ Словарь</button>' +
      '<button class="btn sm ghost" data-a="exitRoom">Выйти</button>' +
      '</div></header>';
  }

  // ---------- GAME MAIN ----------
  function viewGame(S) {
    var r = S.room;
    var g = r.game;
    var me = g.me;

    if (r.status === 'finished' || g.finished) {
      return viewReport(S);
    }

    if (r.allHumansDead) {
      return viewTop(S) + viewSpectate(S);
    }

    if (me && me.dead) {
      return viewTop(S) + viewBankruptWait(S);
    }

    if (r.phaseMode === 'retro') {
      return viewTop(S) + '<main class="wrap game-layout"><section class="stack">' + viewRetro(S) + '</section><aside class="side-panel">' + viewSide(S) + '</aside></main>';
    }

    var mySlotObj = r.slots.find(function (s) { return s.isMe; });
    if (mySlotObj && mySlotObj.submitted) {
      return viewTop(S) + '<main class="wrap game-layout"><section class="stack">' + viewWaiting(S) + '</section><aside class="side-panel">' + viewSide(S) + '</aside></main>';
    }

    var unreadInbox = me.inbox.filter(function (x) { return x.req && !x.done; }).length;
    var pendingCase = (me.caseItem && !me.caseItem.done) || (me.mini && (!me.mini.done || me.mini.awaitAccept));
    var capCheck = calcCapUsage(S.meta, g, S.dec);
    var spend = calcSpend(S.meta, g, S.dec);
    var availCash = me.cash + (S.dec.loan || 0) + me.overdraftLimit;
    var budgetBad = spend.total > 0 && spend.total > Math.max(0, availCash);

    var tabs = '<div class="step-tabs">' +
      '<button class="step-tab' + (S.tab === 'news' ? ' active' : '') + '" data-a="setTab" data-tab="news"><span>1. Новости и дела</span>' +
      (unreadInbox ? '<span class="badge">' + unreadInbox + '</span>' : '<span class="badge ok">✓</span>') + '</button>' +
      '<button class="step-tab' + (S.tab === 'product' ? ' active' : '') + '" data-a="setTab" data-tab="product"><span>2. Продукт</span>' +
      (!capCheck.ok ? '<span class="badge">!</span>' : '<span class="chip xs">' + (S.dec.plan || []).length + '</span>') + '</button>' +
      '<button class="step-tab' + (S.tab === 'market' ? ' active' : '') + '" data-a="setTab" data-tab="market"><span>3. Цена и реклама</span>' +
      (budgetBad ? '<span class="badge">!</span>' : '<span class="chip xs">' + fmtK(spend.total) + '</span>') + '</button>' +
      '</div>';

    var body = S.tab === 'news' ? viewTabNews(S) : S.tab === 'product' ? viewTabProduct(S, capCheck) : viewTabMarket(S, spend);

    var fixedCost = me.team.reduce(function (a, m) { return a + m.sal; }, 0) + S.meta.cfg.rentBase + S.meta.cfg.rentPerEmployee * me.team.length;
    var leftBeforeRev = me.cash + (S.dec.loan || 0) - (S.dec.repay || 0) - spend.total - fixedCost;

    var ctaText = pendingCase ? 'Дальше: ситуация месяца →' : 'Запустить месяц! 🚀';
    var blockerHint = unreadInbox ? 'Ответь на вопрос во вкладке «Новости»'
      : !capCheck.ok ? capCheck.errs[0]
      : budgetBad ? 'Расходы превышают доступные деньги — уменьши траты'
      : 'Всё готово к запуску месяца!';

    var dock = '<div class="submit-dock">' +
      '<div><div class="small"><b>Траты месяца:</b> <span class="num">' + fmt(spend.total) + '</span> · Зарплаты: <span class="num">~' + fmt(fixedCost) + '</span></div>' +
      '<div class="xs ' + (unreadInbox || !capCheck.ok || budgetBad ? 'warn' : 't2') + '">' + esc(blockerHint) + ' · Останется до выручки: <b class="' + (leftBeforeRev < 0 ? 'bad' : '') + '">' + fmt(leftBeforeRev) + '</b></div></div>' +
      '<button class="btn primary lg" data-a="launchMonth">' + ctaText + '</button>' +
      '</div>';

    return viewTop(S) + '<main class="wrap game-layout"><section class="stack">' +
      tabs + body + dock +
      '</section><aside class="side-panel">' + viewSide(S) + '</aside></main>';
  }

  // ---------- TAB 1: NEWS & INBOX ----------
  function viewTabNews(S) {
    var g = S.room.game;
    var me = g.me;
    var out = [];

    if (g.settings.hints && g.round <= 4) {
      var mObj = S.meta.mentors.find(function (m) { return m.id === g.mentor; }) || S.meta.mentors[0];
      var tips = {
        1: 'Это первый месяц! Ответь на входящие карточки, потом перейди в «Продукт» и выбери 1–2 улучшения.',
        2: 'Обращай внимание на слухи — большинство сбываются, но примерно 1 из 5 бывает ложным.',
        3: 'Скоро откроются новые сегменты клиентов и найм! Следи, чтобы деньги не ушли в минус.',
        4: 'Появились новые сегменты и поиск в рекламе — можно расти быстрее!'
      };
      out.push('<div class="mentor-bar"><div class="mentor-av">' + mObj.e + '</div><div><b>' + esc(mObj.n) + '</b> <span class="xs muted">(' + esc(mObj.who) + ')</span><p class="small t2">' + esc(tips[g.round] || tips[4]) + '</p></div></div>');
    }

    if (g.sprint) {
      out.push('<div class="card highlight"><b>🔥 Финальный спринт!</b><p class="small t2">Рынок вырос на +25% до конца игры. Отличный момент, чтобы вырваться в лидеры!</p></div>');
    }

    if (g.investRound && me.mini && me.mini.type === 'pitch') {
      out.push('<div class="card info-box"><b>💼 В этом месяце встреча с инвестором!</b><p class="small t2">После настройки продукта и рекламы тебя ждёт питч — можно получить крупную сумму на рост.</p></div>');
    }

    if (me.pendMsgs && me.pendMsgs.length) {
      out.push('<div class="card stack tight"><h3>⏳ Пришли последствия прошлых решений</h3>' +
        me.pendMsgs.map(function (m) {
          return '<div class="sub small"><b class="' + (m.bad ? 'bad' : 'info') + '">' + esc(m.t) + ':</b> ' + esc(m.m) + '</div>';
        }).join('') + '</div>');
    }

    var evs = g.market.thisEvents || [];
    var rumors = g.market.rumors || [];
    if (evs.length || rumors.length) {
      out.push('<div class="card stack tight"><h3>⚡ Новости и слухи рынка</h3>' +
        evs.map(function (e) {
          return '<div class="sub"><b>⚡ ' + esc(e.n) + '</b><p class="small t2">' + esc(e.d) + '</p><span class="xs muted">Действует ' + e.dur + ' мес.</span></div>';
        }).join('') +
        rumors.map(function (rm) {
          return '<div class="row small"><span class="chip">💬 Слух</span><span class="t2 grow">«' + esc(rm.t) + '»</span></div>';
        }).join('') +
        '</div>');
    }

    out.push('<div class="stack"><h3>📬 Входящие ситуации (' + me.inbox.filter(function (x) { return x.done; }).length + '/' + me.inbox.length + ')</h3>' +
      me.inbox.map(function (it) { return renderChoiceCard(it, 'chooseInbox'); }).join('') +
      '</div>');

    var rivalNews = g.feed.filter(function (f) { return f.r === g.round - 1 && f.co !== me.id; }).slice(-6);
    if (rivalNews.length) {
      out.push('<div class="card stack tight"><h3>👀 Что сделали конкуренты</h3>' +
        rivalNews.map(function (f) {
          return '<div class="xs t2">• ' + esc(f.t) + '</div>';
        }).join('') + '</div>');
    }

    return '<div class="stack">' + out.join('') + '</div>';
  }

  function renderChoiceCard(it, actionName) {
    var kindLabel = { letter: '📩 Письмо', story: '👥 Команда', event: '⚡ Событие', crisis: '🚨 Кризис', case: '🧠 Ситуация' }[it.kind] || '📩 Вопрос';
    var cls = it.crisis ? 'card bad-box stack tight' : (!it.done ? 'card highlight stack tight' : 'card stack tight');
    return '<article class="' + cls + '">' +
      '<div class="row between"><span class="xs muted">' + kindLabel + ' · ' + esc(it.from) + '</span>' +
      (it.done ? '<span class="chip good">✓ Решено</span>' : '<span class="chip warn">Нужен ответ</span>') + '</div>' +
      '<h3>' + esc(it.title) + '</h3>' +
      '<p class="t2 small">' + esc(it.text) + '</p>' +
      '<div class="opt-list" style="margin-top:4px">' +
      it.opts.map(function (o, i) {
        var chosen = it.done && it.chosen === i;
        return '<button class="opt-btn' + (chosen ? ' chosen' : '') + '" ' +
          (it.done ? 'disabled' : 'data-a="' + actionName + '" data-id="' + esc(it.id) + '" data-i="' + i + '"') + '>' +
          '<b>' + esc(o.t) + '</b>' +
          (o.d ? '<span class="xs t2">' + esc(o.d) + '</span>' : '') +
          '</button>';
      }).join('') +
      '</div>' +
      (it.done && it.result ? '<div class="sub small good">→ ' + esc(it.result) + '</div>' : '') +
      (it.done && it.principle ? '<div class="sub small info"><b>💡 Совет продакта:</b> ' + esc(it.principle) + '</div>' : '') +
      '</article>';
  }

  // ---------- TAB 2: PRODUCT & TEAM ----------
  function viewTabProduct(S, capCheck) {
    var g = S.room.game;
    var me = g.me;
    var dec = S.dec;
    var meta = S.meta;
    var out = [];

    var avgMorale = Math.round(me.team.reduce(function (a, m) { return a + m.morale; }, 0) / Math.max(1, me.team.length));
    var moodEmoji = avgMorale >= 70 ? '😄' : avgMorale >= 45 ? '😐' : '😫';
    var tdStatus = me.td > 75 ? '<span class="bad">Критично! Возможны сбои</span>'
      : me.td > 50 ? '<span class="warn">Много! Команда тормозит −15%</span>'
      : '<span class="good">Норма</span>';

    var rolePills = Object.keys(meta.roles).map(function (r) {
      var cVal = capCheck.cap[r] || 0;
      var nVal = capCheck.need[r] || 0;
      if (cVal === 0 && nVal === 0) return '';
      var over = nVal > cVal + 0.05;
      return '<div class="sub row between" style="padding:8px 12px">' +
        '<span class="small">' + meta.roles[r].icon + ' ' + meta.roles[r].n + '</span>' +
        '<b class="num small ' + (over ? 'bad' : nVal > 0 ? 'good' : 'muted') + '">' + nVal.toFixed(1).replace('.', ',') + ' / ' + cVal.toFixed(1).replace('.', ',') + '</b>' +
        '</div>';
    }).join('');

    out.push('<div class="card stack tight">' +
      '<div class="row between"><div><h3>Силы команды на этот месяц</h3><p class="xs muted">Выбери задачи так, чтобы хватило сил специалистов.</p></div>' +
      (g.stage >= 2 ? '<label class="toggle xs"><input type="checkbox" data-a="toggleOvertime" ' + (dec.overtime ? 'checked' : '') + '> Переработки (+20% сил, −настроение)</label>' : '') +
      '</div>' +
      '<div class="grid3">' + rolePills + '</div>' +
      '<div class="row between xs muted" style="margin-top:4px">' +
      '<span>Команда: <b>' + me.team.length + ' чел.</b> · Настроение: ' + moodEmoji + ' <b>' + avgMorale + '/100</b></span>' +
      '<span>Бардак в коде' + qTip('td') + ': <b>' + Math.round(me.td) + '/100</b> (' + tdStatus + ')</span>' +
      '</div>' +
      (!capCheck.ok ? '<div class="sub small bad">⚠️ ' + esc(capCheck.errs.join('; ')) + '</div>' : '') +
      '</div>');

    if (me.active.length) {
      out.push('<div class="card stack tight"><h3>🔨 Сейчас в работе</h3>' +
        '<div class="bk-grid">' + me.active.map(function (a) {
          return '<div class="bk-card">' +
            '<div class="row between"><b>' + esc(a.card.t) + '</b><span class="chip info">осталось ' + a.left + ' мес.</span></div>' +
            '<div class="xs t2">' + (METRIC_ICONS[a.card.m] || a.card.m) + ': <b>' + rangeText(a.card) + '</b></div>' +
            '<button class="btn sm ghost" data-a="cancelActive" data-id="' + esc(a.card.id) + '">Отменить задачу</button>' +
            '</div>';
        }).join('') + '</div></div>');
    }

    var sorted = me.backlog.slice();
    sorted.sort(function (a, b) {
      if (S.sort === 'cost') return a.cost - b.cost;
      if (S.sort === 'conf') return b.conf - a.conf;
      return (b.conf / b.cost) - (a.conf / a.cost);
    });

    out.push('<div class="card stack">' +
      '<div class="row between"><div><h3>💡 Идеи для продукта</h3><p class="xs muted">Нажимай «Взять в работу» на карточках, которые хочешь сделать сейчас.</p></div>' +
      '<div class="row">' +
      [['smart', 'Лучшие'], ['cost', 'Быстрые'], ['conf', 'Точные']].map(function (s) {
        return '<button class="btn sm' + (S.sort === s[0] ? ' on' : '') + '" data-a="setSort" data-k="' + s[0] + '">' + s[1] + '</button>';
      }).join('') + '</div></div>' +
      '<div class="bk-grid">' +
      sorted.map(function (k) {
        var picked = (dec.plan || []).find(function (p) { return p.id === k.id; });
        var needStr = Object.keys(k.r).map(function (r) {
          var v = Math.round(k.r[r] * (picked && picked.fast ? 0.7 : 1) / k.dur * 10) / 10;
          return meta.roles[r].s + ' ' + String(v).replace('.', ',');
        }).join(', ');
        return '<div class="bk-card' + (picked ? ' sel' : '') + '">' +
          '<div class="row between" style="align-items:flex-start"><b>' + esc(k.t) + '</b>' + (k.tested ? '<span class="chip good">A/B ✓</span>' : '') + '</div>' +
          '<div class="small info"><b>' + (METRIC_ICONS[k.m] || k.m) + ': ' + rangeText(k) + '</b></div>' +
          '<div class="row xs muted"><span>⚡ ' + needStr + '</span><span>·</span><span>⏱ ' + k.dur + ' мес.</span></div>' +
          '<div class="row between xs muted"><span>Точность прогноза: ' + confDots(k.conf) + ' ' + k.conf + '%</span><span>' + esc(k.src) + '</span></div>' +
          '<div class="row between" style="margin-top:auto">' +
          '<button class="btn sm ' + (picked ? 'on' : 'primary') + ' grow" data-a="toggleCard" data-id="' + esc(k.id) + '">' + (picked ? '✓ В плане' : '+ Взять в работу') + '</button>' +
          '</div>' +
          (picked && g.stage >= 2 ? '<label class="toggle xs"><input type="checkbox" data-a="toggleFast" data-id="' + esc(k.id) + '" ' + (picked.fast ? 'checked' : '') + '> Ускорить (−30% сил, но +бардак в коде)</label>' : '') +
          '</div>';
      }).join('') +
      '</div></div>');

    // Исследования и найм: открываются понятно и без перегруза
    if (g.stage >= 2) {
      out.push(viewResearchFold(S));
      out.push(viewTeamFold(S));
    } else {
      out.push('<div class="card row between">' +
        '<div><b>🔍 Хочешь узнать, чего хотят клиенты?</b><p class="xs t2">Проведи короткое интервью с клиентом (мини-игра в конце хода). Наём и A/B-тесты откроются со 2-го этапа!</p></div>' +
        renderInterviewBtn(S) + '</div>');
    }

    return '<div class="stack">' + out.join('') + '</div>';
  }

  function renderInterviewBtn(S) {
    var g = S.room.game;
    var me = g.me;
    var hasIv = (S.dec.research || []).some(function (r) { return r.type === 'interview'; });
    var blocked = me.mini && !me.mini.done && me.mini.type !== 'interview';
    if (blocked) return '<span class="chip">В этом мес. уже есть мини-игра</span>';
    return '<button class="btn sm ' + (hasIv ? 'on' : '') + '" data-a="toggleInterview" data-seg="0">' +
      (hasIv ? '✓ Интервью заказано (1 500)' : 'Интервью с клиентом · 1 500') + '</button>';
  }

  function viewResearchFold(S) {
    var g = S.room.game;
    var me = g.me;
    var dec = S.dec;
    var meta = S.meta;
    var keys = Object.keys(meta.research);
    var activeCount = (dec.research || []).length;

    return '<details class="fold"' + (activeCount > 0 ? ' open' : '') + '>' +
      '<summary><span>🔍 Исследования и A/B-тесты ' + (activeCount ? '<span class="chip info">выбрано: ' + activeCount + '</span>' : '') + '</span><span class="xs muted">раскрыть</span></summary>' +
      '<div class="stack tight">' +
      keys.map(function (k) {
        var r = meta.research[k];
        var on = (dec.research || []).some(function (x) { return x.type === k; });
        var needStr = Object.keys(r.r).map(function (rk) { return meta.roles[rk].s + ' ' + r.r[rk]; }).join(', ');
        var extra = '';
        if (k === 'interview' && !on) {
          extra = '<select id="iv-seg-sel">' + g.market.segs.filter(function (s) { return me.segOpen[s.i]; }).map(function (s) {
            return '<option value="' + s.i + '">' + esc(s.n) + '</option>';
          }).join('') + '</select>';
        }
        if (k === 'ab' && !on) {
          var cands = me.backlog.filter(function (x) { return !x.tested && !x.abPending; });
          extra = cands.length ? '<select id="ab-card-sel">' + cands.map(function (x) {
            return '<option value="' + x.id + '">' + esc(x.t) + '</option>';
          }).join('') + '</select>' : '<span class="xs muted">Нет карточек</span>';
        }
        var blocked = k === 'interview' && me.mini && !me.mini.done && me.mini.type !== 'interview';
        return '<div class="sub row between">' +
          '<div class="grow"><b>' + esc(r.n) + '</b> <span class="xs muted">· ' + fmt(r.cost) + ' · ' + needStr + '</span><p class="xs t2">' + esc(r.d) + '</p></div>' +
          (blocked ? '<span class="chip">Есть другая мини-игра</span>'
            : '<div class="row">' + extra + '<button class="btn sm ' + (on ? 'on' : '') + '" data-a="toggleResearch" data-k="' + k + '">' + (on ? '✓ Отменить' : 'Заказать') + '</button></div>') +
          '</div>';
      }).join('') +
      '</div></details>';
  }

  function viewTeamFold(S) {
    var g = S.room.game;
    var me = g.me;
    var dec = S.dec;
    var meta = S.meta;
    return '<details class="fold">' +
      '<summary><span>👥 Нанять или уволить сотрудников (' + me.team.length + '/' + meta.cfg.maxTeam + ')</span><span class="xs muted">поиск стоит ' + fmt(meta.cfg.hireFee) + '</span></summary>' +
      '<div class="stack tight">' +
      '<div class="row">' + Object.keys(meta.roles).map(function (r) {
        return '<button class="btn sm" data-a="hireRole" data-k="' + r + '">+ ' + meta.roles[r].icon + ' ' + meta.roles[r].n + ' (' + fmt(meta.cfg.salary[r]) + '/мес)</button>';
      }).join('') + '</div>' +
      ((dec.hire || []).length ? '<div class="row">' + dec.hire.map(function (r, idx) {
        return '<span class="chip info">+ ' + meta.roles[r].n + ' <button class="btn sm ghost" style="min-height:20px;padding:0 4px" data-a="unhire" data-i="' + idx + '">×</button></span>';
      }).join('') + '</div>' : '') +
      '<div class="tbl-wrap"><table><thead><tr><th>Имя</th><th>Роль</th><th class="n">Навык</th><th class="n">Настроение</th><th class="n">Зарплата</th><th></th></tr></thead><tbody>' +
      me.team.map(function (m) {
        var fired = (dec.fire || []).indexOf(m.id) >= 0;
        return '<tr style="' + (fired ? 'opacity:0.45' : '') + '"><td>' + esc(m.n) + (m.newbie ? ' <span class="chip">новичок</span>' : '') + '</td>' +
          '<td>' + meta.roles[m.role].n + '</td><td class="n">' + m.skill + '/5</td><td class="n">' + Math.round(m.morale) + '</td><td class="n">' + fmt(m.sal) + '</td>' +
          '<td><button class="btn sm ' + (fired ? 'on' : 'danger') + '" data-a="toggleFire" data-id="' + esc(m.id) + '">' + (fired ? 'Оставить' : 'Уволить') + '</button></td></tr>';
      }).join('') +
      '</tbody></table></div></div></details>';
  }

  // ---------- TAB 3: MARKET & BUDGET ----------
  function viewTabMarket(S, spend) {
    var g = S.room.game;
    var me = g.me;
    var dec = S.dec;
    var meta = S.meta;
    var p = g.params;
    var out = [];

    // 1. Price
    var rivals = g.rivals.filter(function (r) { return !r.dead && r.id !== me.id; });
    var avgP = rivals.length ? rivals.reduce(function (a, r) { return a + r.price; }, 0) / rivals.length : p.ref;
    var ratio = dec.price / Math.max(1, avgP);
    var pinPct = Math.max(5, Math.min(95, (ratio - 0.5) * 100));
    var priceBadge = ratio < 0.9 ? '<span class="chip good">💚 Дешевле рынка — привлекает массово</span>'
      : ratio > 1.12 ? '<span class="chip warn">👑 Дороже рынка — для ценителей качества</span>'
      : '<span class="chip info">💙 Как в среднем по рынку</span>';

    var step = p.ref >= 50 ? 5 : p.ref >= 10 ? 1 : 0.5;
    out.push('<div class="card stack tight">' +
      '<div class="row between"><h3>🏷 Цена продукта</h3>' + priceBadge + '</div>' +
      '<div class="row">' +
      '<button class="btn" data-a="stepPrice" data-d="-' + step + '">−</button>' +
      '<input type="number" step="' + step + '" min="0.5" data-in="price" value="' + Number(dec.price).toFixed(1) + '">' +
      '<button class="btn" data-a="stepPrice" data-d="' + step + '">+</button>' +
      '<span class="small t2">Средняя у соперников: <b class="num">' + fmt(avgP) + '</b></span>' +
      '</div>' +
      '<div class="price-scale"><div class="price-pin" style="left:' + pinPct + '%"></div></div>' +
      '<div class="row between xs muted"><span>Дёшево (больше покупок)</span><span>Средняя</span><span>Премиум (больше доход с чека)</span></div>' +
      (g.stage >= 3 ? '<div class="row" style="margin-top:8px"><label class="field grow"><span class="label">Временная скидка: ' + Math.round((dec.discount || 0) * 100) + '%</span><input type="range" min="0" max="0.3" step="0.05" data-in="discount" value="' + (dec.discount || 0) + '"></label>' +
        (p.t === 'sub' ? '<label class="toggle small"><input type="checkbox" data-a="toggleTiers" ' + (dec.tiers ? 'checked' : '') + '> Разные тарифы для сегментов</label>' : '') + '</div>' : '') +
      '</div>');

    // 2. Channels
    var activeCh = meta.channels.filter(function (ch) { return ch.stage <= g.stage; });
    var lockedCh = meta.channels.filter(function (ch) { return ch.stage > g.stage; });
    out.push('<div class="card stack">' +
      '<div><h3>📣 Реклама</h3><p class="xs muted">Чем больше влить в один канал, тем дороже каждый новый человек (эффект насыщения' + qTip('saturation') + ').</p></div>' +
      activeCh.map(function (ch) {
        var v = (dec.ch && dec.ch[ch.id]) || 0;
        var maxV = Math.round(ch.sat * 3 / 500) * 500;
        var sat = 1 - Math.exp(-v / ch.sat);
        var reach = Math.round(ch.max * sat);
        var satLabel = sat > 0.7 ? '<span class="warn">перегрет</span>' : sat > 0.35 ? '<span class="info">норм</span>' : '<span class="good">свежий</span>';
        return '<div class="sub stack tight">' +
          '<div class="row between"><b>' + esc(ch.n) + '</b><b class="num">' + fmt(v) + '</b></div>' +
          '<input type="range" min="0" max="' + maxV + '" step="500" value="' + v + '" data-in="channel" data-k="' + ch.id + '">' +
          '<div class="row between xs muted"><span>' + esc(ch.d) + '</span><span>Охват ~<b>' + fmt(reach) + '</b> · ' + satLabel + '</span></div>' +
          '</div>';
      }).join('') +
      (lockedCh.length ? '<div class="xs muted">🔒 Позже откроются: ' + lockedCh.map(function (x) { return x.n + ' (этап ' + x.stage + ')'; }).join(', ') + '</div>' : '') +
      '</div>');

    // 3. Capacity / Stock
    out.push(renderCapacityCard(S));

    // 4. Special options (Bet, New market, Auctions, Loans)
    var extras = [];
    if (me.bet) {
      extras.push('<div class="card highlight stack tight"><div class="row between"><h3>🎲 ' + esc(me.bet.n) + '</h3><span class="chip info">Шанс ' + Math.round(me.bet.p * 100) + '%</span></div>' +
        '<p class="small t2">' + esc(me.bet.d) + '</p>' +
        '<p class="xs muted">Участие: <b>' + fmt(me.bet.cost) + '</b> · Выигрыш: ' + esc(me.bet.wt) + '</p>' +
        '<label class="toggle"><input type="checkbox" data-a="toggleBet" ' + (dec.bet ? 'checked' : '') + '> <b>Рискнуть и поучаствовать!</b></label></div>');
    }

    if (g.stage >= 3 && !me.segOpen[3]) {
      var seg4 = g.market.segs[3];
      extras.push('<div class="card info-box stack tight"><h3>🌍 Выход на новый рынок: «' + esc(seg4.n) + '»</h3>' +
        '<p class="small t2">' + esc(seg4.job) + '. Вход стоит <b>' + fmt(meta.cfg.entryCost) + '</b>.</p>' +
        '<label class="toggle"><input type="checkbox" data-a="toggleEnter" ' + (dec.enter ? 'checked' : '') + '> Открыть этот рынок</label></div>');
    }

    if (g.stage >= 2 && g.auctions.length) {
      extras.push('<details class="fold"><summary><span>🔨 Закрытые аукционы за бонусы (' + g.auctions.length + ')</span><span class="xs muted">кто больше поставит</span></summary>' +
        '<div class="stack tight">' + g.auctions.map(function (sl) {
          var b = (dec.bids && dec.bids[sl.id]) || 0;
          return '<div class="sub row between"><div class="grow"><b>' + esc(sl.n) + '</b><p class="xs t2">' + esc(sl.d) + '</p><span class="xs muted">Минимум: ' + fmt(sl.min) + ' (проигравшим вернут 80%)</span></div>' +
            '<input type="number" min="0" step="500" value="' + b + '" data-in="bid" data-k="' + sl.id + '"></div>';
        }).join('') + '</div></details>');
    }

    var needCashHelp = me.cash < 25000 || me.debtTotal > 0;
    extras.push('<details class="fold"' + (needCashHelp ? ' open' : '') + '><summary><span>🏦 Банк и кредиты ' + (me.debtTotal > 0 ? '<span class="chip warn">долг: ' + fmt(me.debtTotal) + '</span>' : '') + '</span><span class="xs muted">если не хватает денег</span></summary>' +
      '<div class="grid2">' +
      '<label class="field"><span class="label">Взять кредит (до ' + fmt(me.loanLimit) + '): <b>' + fmt(dec.loan || 0) + '</b></span>' +
      '<input type="range" min="0" max="' + me.loanLimit + '" step="1000" value="' + (dec.loan || 0) + '" data-in="loan" ' + (me.loanLimit ? '' : 'disabled') + '>' +
      '<span class="xs muted">Ставка ' + pct(meta.cfg.loanRate, 1) + ' в месяц на ' + meta.cfg.loanTerm + ' мес.</span></label>' +
      '<label class="field"><span class="label">Погасить досрочно: <b>' + fmt(dec.repay || 0) + '</b></span>' +
      '<input type="range" min="0" max="' + Math.max(0, Math.min(me.debtTotal, Math.max(0, me.cash))) + '" step="1000" value="' + (dec.repay || 0) + '" data-in="repay" ' + (me.debtTotal ? '' : 'disabled') + '>' +
      '<span class="xs muted">Текущий долг: ' + fmt(me.debtTotal) + '</span></label>' +
      '</div></details>');

    return '<div class="stack">' + out.concat(extras).join('') + '</div>';
  }

  function renderCapacityCard(S) {
    var g = S.room.game;
    var me = g.me;
    var dec = S.dec;
    var p = g.params;
    var hLast = me.hist[me.hist.length - 1];
    if (p.t === 'sub') {
      var capU = (me.units + (dec.units || 0)) * p.unit.per * (1 + me.capxP);
      var tight = capU < me.customersTotal * 1.15;
      return '<div class="card stack tight"><h3>🖥 Серверы (вместимость)</h3>' +
        '<div class="row"><button class="btn sm" data-a="stepUnits" data-d="-1">−</button>' +
        '<b class="num">' + (me.units + (dec.units || 0)) + ' шт.</b>' +
        '<button class="btn sm" data-a="stepUnits" data-d="1">+</button>' +
        '<span class="small t2">Хватит на <b>~' + fmt(capU) + '</b> чел. Сейчас у вас: <b>' + fmt(me.customersTotal) + '</b>. (' + fmt(p.unit.cost) + '/мес за шт.)</span></div>' +
        (tight ? '<p class="xs warn">⚠️ Запас маленький — добавьте сервер, чтобы новые клиенты не упирались в потолок!</p>' : '') +
        (hLast && hLast.lost > 2 ? '<p class="xs bad">В прошлом месяце не смогли подключить ~' + fmt(hLast.lost) + ' человек.</p>' : '') +
        '</div>';
    }
    if (p.t === 'inv') {
      var pipe = me.pipe.filter(function (x) { return x.kind === 'stock'; });
      return '<div class="card stack tight"><h3>📦 Склад и закупка товара</h3>' +
        '<div class="row"><label class="field"><span class="label">Заказать ещё, шт.</span><input type="number" min="0" step="50" value="' + (dec.buy || 0) + '" data-in="buy"></label>' +
        '<div class="small t2 grow">Сейчас на складе: <b>' + fmt(me.stock) + ' шт.</b>' + (pipe.length ? ' · В пути: ' + pipe.map(function (x) { return fmt(x.units) + ' (мес. ' + x.arrive + ')'; }).join(', ') : '') + '<br>Следующий месяц (' + esc(g.nextMonthName) + '): сезонность ×' + g.ind.season[(g.month + 1) % 12] + '</div></div>' +
        (hLast && hLast.lost > 2 ? '<p class="xs bad">В прошлом месяце не хватило товара на ~' + fmt(hLast.lost) + ' заказов!</p>' : '') +
        '</div>';
    }
    var pipeU = me.pipe.filter(function (x) { return x.kind === 'units'; }).reduce(function (a, x) { return a + x.units; }, 0);
    var totalU = me.units + pipeU + (dec.units || 0);
    return '<div class="card stack tight"><h3>🚐 Мощности: ' + esc(p.unit.n) + '</h3>' +
      '<div class="row"><button class="btn sm" data-a="stepUnits" data-d="-1">−</button>' +
      '<b class="num">' + totalU + ' шт.</b>' +
      '<button class="btn sm" data-a="stepUnits" data-d="1">+</button>' +
      '<span class="small t2">1 единица = ~' + fmt(p.unit.per * (1 + me.capxP)) + ' ' + esc(p.unit.w) + '. Новые выходят через ' + p.unit.lead + ' мес.</span></div>' +
      (hLast && hLast.lost > 2 ? '<p class="xs bad">В прошлом месяце упустили ~' + fmt(hLast.lost) + ' заказов из-за нехватки мощностей!</p>' : '') +
      '</div>';
  }

  // ---------- WAITING SCREEN ----------
  function viewWaiting(S) {
    var r = S.room;
    return '<div class="card highlight stack">' +
      '<h2>✅ Ход отправлен!</h2>' +
      '<p class="t2">Ждём, пока остальные игроки завершат месяц. Как только все будут готовы, откроются общие итоги!</p>' +
      '<div class="stack tight">' + r.slots.filter(function (s) { return s.occupied && !s.dead; }).map(function (s) {
        return '<div class="sub row between"><span>Игрок №' + s.slot + ': <b>' + esc(s.name) + '</b></span>' +
          (s.submitted ? '<span class="chip good">✓ Готов</span>' : '<span class="chip warn">⏳ Выбирает...</span>') + '</div>';
      }).join('') + '</div>' +
      (r.isHost ? '<div><button class="btn sm ghost" data-a="forceAdvance">Завершить раунд не дожидаясь (для тех, кто отошёл)</button></div>' : '') +
      '</div>';
  }

  // ---------- RETRO ----------
  function viewRetro(S) {
    var r = S.room;
    var g = r.game;
    var me = g.me;
    var res = g.results;
    var myRes = res && res.my;
    if (!myRes) return '<div class="card">Нет данных за месяц.</div>';

    var mySlotObj = r.slots.find(function (s) { return s.isMe; });
    var ready = mySlotObj && mySlotObj.retroReady;

    var out = [];
    if (me.crisis && !me.dead) {
      out.push('<div class="card bad-box"><h3 class="bad">🚨 Денег нет — следующий месяц кризисный!</h3><p class="small t2">На счёте ' + fmt(me.cash) + ' при лимите минуса ' + fmt(me.overdraftLimit) + '. В начале следующего месяца придётся принять антикризисное решение.</p></div>');
    }

    var rk = res.rank.find(function (x) { return x.id === me.id; });
    var place = res.rank.indexOf(rk) + 1;
    var mv = rk && rk.prev ? rk.prev - place : 0;

    out.push('<div class="card stack">' +
      '<div><div class="label">Итоги месяца ' + res.round + '</div><h2>Что получилось?</h2></div>' +
      '<div class="kpis">' +
      '<div class="kpi"><div class="label">Клиенты</div><div class="kpi-val">' + fmt(myRes.cust1) + '</div><div>' + deltaBadge(myRes.cust1 - myRes.cust0) + '</div></div>' +
      '<div class="kpi"><div class="label">Деньги</div><div class="kpi-val ' + (myRes.cash1 < 0 ? 'bad' : '') + '">' + fmt(myRes.cash1) + '</div><div>' + deltaBadge(myRes.cash1 - myRes.cash0) + '</div></div>' +
      '<div class="kpi"><div class="label">Прибыль</div><div class="kpi-val ' + (myRes.op < 0 ? 'bad' : 'good') + '">' + fmt(myRes.op) + '</div><div class="xs muted">выручка ' + fmt(myRes.rev) + '</div></div>' +
      '<div class="kpi"><div class="label">Место в гонке</div><div class="kpi-val">' + place + ' / ' + res.rank.length + '</div><div>' + (mv ? deltaBadge(mv) : '<span class="xs muted">оценка ' + fmtK(myRes.val1) + '</span>') + '</div></div>' +
      '</div></div>');

    (res.bets || []).forEach(function (b) {
      out.push('<div class="card ' + (b.win ? 'highlight' : 'bad-box') + '"><h3>' + (b.win ? '🎉 Ставка сыграла: ' : '💨 Ставка не прошла: ') + esc(b.n) + '</h3><p class="small t2">' + esc(b.t) + '</p></div>');
    });

    out.push('<div class="card stack tight"><h3>🔎 Почему так вышло?</h3>' +
      (myRes.drivers.length ? C.barList(myRes.drivers.map(function (d) { return { n: d.t, v: Math.round(d.imp) }; })) : '<p class="small t2">Сильных отличий от среднего по рынку не было.</p>') +
      (myRes.lost > 2 ? '<p class="xs warn">Упущенный спрос: ~' + fmt(myRes.lost) + ' — не хватило мощностей или товара на складе.</p>' : '') +
      '</div>');

    if (myRes.releases && myRes.releases.length) {
      out.push('<div class="card stack tight"><h3>🚀 Что выпустила команда</h3>' +
        myRes.releases.map(function (rel) {
          if (rel.delayed) return '<div class="sub small warn"><b>' + esc(rel.card.t) + '</b> — задержка ещё на 1 месяц</div>';
          return '<div class="sub small"><b>' + esc(rel.card.t) + '</b>' + (rel.bug ? ' <span class="chip bad">с багами (эффект ×0,5)</span>' : ' <span class="chip good">успешно!</span>') + '</div>';
        }).join('') + '</div>');
    }

    if (res.lines && res.lines.length) {
      out.push('<div class="card stack tight"><h3>💬 Соперники комментируют</h3>' +
        res.lines.map(function (l) {
          return '<div class="small t2"><b>' + esc(l.who) + ':</b> <i>«' + esc(l.t) + '»</i></div>';
        }).join('') + '</div>');
    }

    var stageEnd = g.round === g.totalRounds || Math.floor((g.round - 1) / (g.totalRounds / 4)) !== Math.floor(g.round / (g.totalRounds / 4));
    if (stageEnd) {
      var mObj = S.meta.mentors.find(function (m) { return m.id === g.mentor; }) || S.meta.mentors[0];
      out.push('<div class="mentor-bar"><div class="mentor-av">' + mObj.e + '</div><div><b>' + esc(mObj.n) + ': этап завершён!</b><p class="small t2">Клиентов сейчас: ' + fmt(myRes.cust1) + ', денег: ' + fmt(myRes.cash1) + ', место: ' + place + '. ' + (g.round < g.totalRounds ? 'В следующем месяце откроются новые возможности!' : 'Подводим финальные итоги!') + '</p></div></div>');
    }

    out.push('<details class="fold"><summary><span>💸 Куда ушли деньги за месяц?</span><span class="xs muted">подробнее</span></summary>' +
      C.barList(myRes.cashSteps.map(function (x) { return { n: x.n, v: Math.round(x.v) }; })) + '</details>');

    var picked = myRes.picked;
    out.push('<div class="card highlight stack tight"><h3>🧠 Главный вывод месяца</h3><p class="xs t2">Проверь, правильно ли ты понял причину результата (+2 к навыку управления):</p>' +
      '<div class="opt-list">' + myRes.concl.map(function (o, i) {
        var cls = picked != null ? (o.ok ? ' correct' : picked === i ? ' chosen' : '') : '';
        return '<button class="opt-btn' + cls + '" ' + (picked != null ? 'disabled' : 'data-a="pickConclusion" data-i="' + i + '"') + '>' +
          '<span>' + esc(o.t) + '</span>' +
          (picked != null ? '<span class="xs ' + (o.ok ? 'good' : picked === i ? 'bad' : 'muted') + '">' + (o.ok ? '✓ Верно по данным!' : picked === i ? '✗ Данные говорят о другом' : '') + '</span>' : '') +
          '</button>';
      }).join('') + '</div></div>');

    if (ready) {
      out.push('<div class="card info-box row between"><div><b>Готовы к следующему месяцу!</b><p class="xs t2">Ждём остальных игроков в комнате...</p></div>' +
        (r.isHost ? '<button class="btn sm" data-a="forceAdvance">Двинуть дальше</button>' : '') + '</div>');
    } else {
      out.push('<div class="row between"><span class="xs muted">Сравни своё место с соперниками в таблице справа →</span>' +
        '<button class="btn primary lg" data-a="nextRound">' + (g.round >= g.totalRounds ? 'Финальные итоги! 🏆' : 'Следующий месяц →') + '</button></div>');
    }

    return '<div class="stack">' + out.join('') + '</div>';
  }

  // ---------- SIDEBAR ----------
  function viewSide(S) {
    var g = S.room.game;
    var me = g.me;
    var maxVal = Math.max.apply(null, g.rivals.map(function (r) { return Math.max(1, r.val); }).concat([1]));

    var raceHtml = '<div class="card stack tight">' +
      '<div class="row between"><h3>🏁 Гонка компаний</h3><span class="xs muted">оценка</span></div>' +
      g.rivals.map(function (x) {
        var isMe = me && x.id === me.id;
        var pctW = Math.max(4, Math.min(100, Math.round(x.val / maxVal * 100)));
        return '<div class="race-row' + (isMe ? ' me' : '') + (x.dead ? ' dead' : '') + '">' +
          '<b class="num xs muted">' + x.rank + '</b>' +
          '<span class="dot" style="background:' + x.color + '"></span>' +
          '<div style="min-width:0"><div class="small" style="white-space:nowrap;overflow:hidden;text-overflow:ellipsis"><b>' + esc(x.name) + '</b>' + (x.human ? '' : ' <span class="xs muted">· бот</span>') + '</div>' +
          '<div class="bar" style="height:5px;margin-top:3px"><i style="width:' + pctW + '%;background:' + x.color + '"></i></div></div>' +
          '<span class="num xs">' + fmtK(x.val) + '</span>' +
          '</div>';
      }).join('') +
      '</div>';

    var feedHtml = '<div class="card stack tight"><h3>📰 Лента рынка</h3>' +
      (g.feed.length ? g.feed.slice(-8).reverse().map(function (f) {
        return '<div class="xs t2"><span class="muted mono">М' + f.r + '</span> ' + esc(f.t) + '</div>';
      }).join('') : '<span class="xs muted">Пока тихо — рынок ждёт первых ходов!</span>') +
      '</div>';

    return raceHtml + feedHtml;
  }

  // ---------- BANKRUPT / SPECTATE ----------
  function viewBankruptWait(S) {
    var me = S.room.game.me;
    return '<main class="wrap" style="padding-block:28px"><div class="card bad-box stack">' +
      '<h2>💥 Ваша компания обанкротилась в месяце ' + me.deadRound + '</h2>' +
      '<p class="t2">Деньги два месяца подряд были глубже лимита овердрафта. Главные причины:</p>' +
      '<ul>' + (me.deathCause || []).map(function (x) { return '<li>' + esc(x) + '</li>'; }).join('') + '</ul>' +
      '<p class="small muted">Другие игроки продолжают гонку — вы увидите общий финал, когда партия закончится.</p>' +
      '</div><div style="margin-top:16px">' + viewSide(S) + '</div></main>';
  }

  function viewSpectate(S) {
    return '<main class="wrap" style="padding-block:28px"><div class="card stack">' +
      '<h2>Все игроки выбыли с рынка</h2>' +
      '<p class="t2">Можно посмотреть, чем закончилась гонка для ботов, или сразу открыть итоговый отчёт.</p>' +
      '<div class="row"><button class="btn primary" data-a="spectateAll">К финальному отчёту →</button></div>' +
      '</div></main>';
  }

  // ---------- FINAL REPORT ----------
  function viewReport(S) {
    var g = S.room.game;
    var rep = g.report;
    if (!rep) return '<div class="wrap">Загрузка отчёта...</div>';
    var top3 = rep.leaderboard.slice(0, 3);
    var medals = ['🥇', '🥈', '🥉'];

    return '<header class="top"><div class="wrap top-inner"><div class="logo"><div class="logo-mark">П</div>Финал игры · Продукт-Сим</div><div class="grow"></div>' +
      '<button class="btn primary sm" data-a="goHome">Сыграть ещё раз</button></div></header>' +
      '<main class="wrap stack" style="padding-block:24px 60px">' +
      '<div class="card highlight stack"><div><div class="label">' + esc(g.ind.e + ' ' + g.ind.n) + ' · ' + g.totalRounds + ' мес.</div>' +
      '<h1 style="margin-top:6px">' + (rep.dead ? 'Банкротство на ' + rep.deadRound + ' мес.' : 'Вы заняли ' + rep.rank + ' место из ' + rep.total + '!') + '</h1></div>' +
      '<div class="kpis">' +
      '<div class="kpi"><div class="label">Оценка компании</div><div class="kpi-val">' + fmtK(rep.val) + '</div></div>' +
      '<div class="kpi"><div class="label">Деньги на счёте</div><div class="kpi-val">' + fmt(rep.cash) + '</div></div>' +
      '<div class="kpi"><div class="label">Клиенты</div><div class="kpi-val">' + fmt(rep.cust) + '</div></div>' +
      '<div class="kpi"><div class="label">Доля рынка</div><div class="kpi-val">' + pct(rep.share, 1) + '</div></div>' +
      '<div class="kpi"><div class="label">Верных выводов</div><div class="kpi-val">' + rep.concl.ok + ' / ' + rep.concl.n + '</div></div>' +
      '</div></div>' +
      '<div class="podium">' + top3.map(function (x, i) {
        return '<div class="podium-card ' + (i === 0 ? 'p1' : '') + '">' +
          '<div style="font-size:2rem">' + medals[i] + '</div>' +
          '<h3 style="margin-top:6px">' + esc(x.name) + '</h3>' +
          '<div class="xs muted">' + esc(x.who) + '</div>' +
          '<div class="num" style="font-size:1.2rem;font-weight:800;margin-top:8px">' + fmtK(x.val) + '</div>' +
          '</div>';
      }).join('') + '</div>' +
      '<div class="grid2">' +
      '<div class="card"><h3>📈 Клиенты по месяцам</h3>' + C.lineChart([{ name: 'Клиенты', color: 'var(--good)', values: rep.series.cust || [] }], { h: 160 }) + '</div>' +
      '<div class="card"><h3>💰 Деньги на счёте</h3>' + C.lineChart([{ name: 'Деньги', color: 'var(--accent)', values: rep.series.cash || [] }], { h: 160 }) + '</div>' +
      '</div>' +
      '<div class="grid2">' +
      '<div class="card stack tight"><h3>✅ Что сработало отлично</h3>' + (rep.good.length ? rep.good.map(function (x) { return '<div class="small t2">• ' + esc(x) + '</div>'; }).join('') : '<div class="small muted">Заметных ярких удач не отмечено</div>') + '</div>' +
      '<div class="card stack tight"><h3>⚠️ Ошибки и потери</h3>' + (rep.errs.concat(rep.bad).length ? rep.errs.concat(rep.bad).map(function (x) { return '<div class="small t2">• ' + esc(x) + '</div>'; }).join('') : '<div class="small good">Крупных ошибок не допущено!</div>') + '</div>' +
      '</div>' +
      '<div class="card stack tight"><h3>💡 Советы на следующую партию</h3>' + rep.rec.map(function (x) { return '<div class="small t2">• ' + esc(x) + '</div>'; }).join('') + '</div>' +
      '<div class="card stack tight"><h3>Полная таблица гонки</h3><div class="tbl-wrap"><table><thead><tr><th>Место</th><th>Компания</th><th>Кто играет</th><th class="n">Оценка</th></tr></thead><tbody>' +
      rep.leaderboard.map(function (x) {
        return '<tr><td class="n">' + x.i + '</td><td><span class="dot" style="background:' + x.color + '"></span> <b>' + esc(x.name) + '</b>' + (x.dead ? ' <span class="chip bad">банкрот</span>' : '') + '</td><td class="t2">' + esc(x.who) + '</td><td class="n">' + fmtK(x.val) + '</td></tr>';
      }).join('') + '</tbody></table></div></div>' +
      '<div class="row"><button class="btn primary lg" data-a="goHome">Сыграть ещё раз с новой стратегией 🚀</button></div>' +
      '</main>';
  }

  // ---------- MODALS: CASE, MINI-GAMES, ANALYTICS, GLOSSARY ----------
  function viewModal(S) {
    if (!S.modal) return '';
    var inner = '';
    if (S.modal === 'glossary') inner = viewGlossaryModal(S);
    else if (S.modal === 'analytics') inner = viewAnalyticsModal(S);
    else if (S.modal === 'case') inner = viewCaseModal(S);

    return '<div class="modal-bg" data-a="modalBg">' +
      '<div class="modal" role="dialog" aria-modal="true">' + inner + '</div></div>';
  }

  function viewGlossaryModal(S) {
    return '<div class="row between"><h2>❓ Простой словарь продакта</h2><button class="btn sm" data-a="closeModal">Закрыть</button></div>' +
      '<p class="small t2">Коротко и без сложных слов — что означают показатели в игре:</p>' +
      '<div class="stack tight">' + S.meta.glossary.map(function (gItem) {
        return '<div class="sub"><b>' + esc(gItem.term) + '</b><p class="small t2" style="margin-top:3px">' + esc(gItem.desc) + '</p></div>';
      }).join('') + '</div>';
  }

  function viewAnalyticsModal(S) {
    var g = S.room.game;
    var me = g.me;
    var h = me.hist[me.hist.length - 1];
    var nd = me.noisyDash;

    var dashHtml = h && nd ? (
      '<div class="kpis">' +
      '<div class="kpi"><div class="label">Отток' + qTip('churn') + '</div><div class="kpi-val">' + pct(nd.churn.mid, 1) + '</div><div class="xs muted">' + pct(Math.max(0, nd.churn.lo), 1) + '…' + pct(nd.churn.hi, 1) + '</div></div>' +
      '<div class="kpi"><div class="label">CAC' + qTip('cac') + '</div><div class="kpi-val">' + (h.cac ? fmt(h.cac) : '—') + '</div></div>' +
      '<div class="kpi"><div class="label">LTV' + qTip('ltv') + '</div><div class="kpi-val">' + fmt(h.ltv) + '</div></div>' +
      '<div class="kpi"><div class="label">NPS' + qTip('nps') + '</div><div class="kpi-val">' + Math.round(nd.nps.mid) + '</div></div>' +
      '</div>'
    ) : '<p class="small t2">После первого завершённого месяца здесь появятся все графики, воронка и цифры.</p>';

    var chartsHtml = me.hist.length >= 2 ? (
      '<div class="grid2">' +
      '<div class="sub"><b>Клиенты</b>' + C.lineChart([{ name: 'Клиенты', color: me.color, values: me.hist.map(function (x) { return x.cust; }) }], { h: 130 }) + '</div>' +
      '<div class="sub"><b>Выручка</b>' + C.lineChart([{ name: 'Выручка', color: 'var(--info)', values: me.hist.map(function (x) { return x.rev; }) }], { h: 130 }) + '</div>' +
      '</div>'
    ) : '';

    var voicesHtml = '<div class="sub stack tight"><b>💬 Что говорят клиенты</b>' +
      (me.voices || []).map(function (v) {
        return '<div class="small"><span class="' + (v.bad ? 'bad' : 'good') + '">' + (v.bad ? '👎' : '👍') + '</span> «' + esc(v.t) + '» <span class="xs muted">(' + esc(v.seg) + ')</span></div>';
      }).join('') + '</div>';

    var segHtml = '<div class="tbl-wrap"><table><thead><tr><th>Сегмент</th><th>Зачем им продукт</th><th class="n">Ваши клиенты</th></tr></thead><tbody>' +
      g.market.segs.map(function (s, idx) {
        return '<tr><td><b>' + esc(s.n) + '</b>' + (me.segOpen[idx] ? '' : ' <span class="chip">закрыт</span>') + '</td><td class="t2">' + esc(s.job) + '</td><td class="n">' + fmt(me.customersBySeg[idx] || 0) + '</td></tr>';
      }).join('') + '</tbody></table></div>';

    var compRes = me.research.comp && me.research.comp.until >= g.round ? me.research.comp : null;
    var intelHtml = compRes ? '<div class="sub stack tight"><b>🕵️ Данные разведки соперников</b><div class="tbl-wrap"><table><thead><tr><th>Компания</th><th class="n">Деньги</th><th class="n">Реклама</th><th class="n">Долг</th></tr></thead><tbody>' +
      compRes.data.map(function (x) { return '<tr><td>' + esc(x.name) + '</td><td class="n">' + fmt(x.cash) + '</td><td class="n">' + fmt(x.mkt) + '</td><td class="n">' + fmt(x.debt) + '</td></tr>'; }).join('') +
      '</tbody></table></div></div>' : '';

    return '<div class="row between"><h2>📊 Подробная аналитика</h2><button class="btn sm" data-a="closeModal">Закрыть</button></div>' +
      dashHtml + chartsHtml + voicesHtml + segHtml + intelHtml;
  }

  function viewCaseModal(S) {
    var g = S.room.game;
    var me = g.me;
    var out = ['<div class="row between"><h2>⚡ Событие перед завершением месяца</h2><button class="btn sm ghost" data-a="closeModal">Вернуться к плану</button></div>'];

    if (me.mini && (!me.mini.done || me.mini.awaitAccept)) {
      out.push(renderMiniGame(S, me.mini));
    }
    if (me.caseItem && !me.caseItem.done) {
      out.push(renderChoiceCard(me.caseItem, 'chooseCase'));
    }

    var allDone = (!me.caseItem || me.caseItem.done) && (!me.mini || (me.mini.done && !me.mini.awaitAccept));
    if (allDone) {
      out.push('<div class="row between"><span class="good small">✓ Всё решено!</span><button class="btn primary lg" data-a="finishLaunchAfterCase">Запустить месяц! 🚀</button></div>');
    }
    return out.join('');
  }

  function renderMiniGame(S, m) {
    var meta = S.meta;
    var g = S.room.game;
    var me = g.me;
    var ms = S.miniState;
    var head = '<div class="row between"><span class="chip info">Мини-игра</span>' +
      (!m.done ? '<button class="btn sm ghost" data-a="miniSkip">Пропустить (−3 к управлению)</button>' : '') + '</div>';

    if (m.type === 'pitch') {
      var inv = m.investor;
      if (m.awaitAccept) {
        var o = m.offer;
        return '<div class="card info-box stack">' + head +
          '<h3>💼 Предложение от «' + esc(inv.n) + '»</h3>' +
          '<div class="kpis"><div class="kpi"><div class="label">Сумма</div><div class="kpi-val">' + fmt(o.amount) + '</div></div>' +
          '<div class="kpi"><div class="label">Доля</div><div class="kpi-val">' + pct(o.share, 1) + '</div></div></div>' +
          '<p class="small t2">Обязательное условие: <b>' + esc(o.kpi.d) + '</b> к месяцу ' + o.due + '.</p>' +
          '<div class="row"><button class="btn primary" data-a="pitchAccept" data-v="1">Принять деньги ✓</button><button class="btn" data-a="pitchAccept" data-v="0">Отказаться и сохранить долю</button></div>' +
          '</div>';
      }
      var hLast = me.hist[me.hist.length - 1] || {};
      var mets = [
        { id: 'newCust', n: 'Новые клиенты', v: fmt(hLast.new || 0) },
        { id: 'growth', n: 'Выручка в месяц', v: fmt(hLast.rev || 0) },
        { id: 'share', n: 'Доля рынка', v: pct(hLast.share || 0) },
        { id: 'margin', n: 'Валовая маржа', v: pct(hLast.gm || 0) },
        { id: 'op', n: 'Прибыль', v: fmt(hLast.op || 0) },
        { id: 'cash', n: 'Деньги на счёте', v: fmt(me.cash) },
        { id: 'retention', n: 'Удержание', v: pct(1 - (hLast.churnRate || 0)) },
        { id: 'nps', n: 'Лояльность (NPS)', v: String(hLast.nps || 0) },
        { id: 'ltv', n: 'LTV / CAC', v: hLast.cac ? (hLast.ltv / hLast.cac).toFixed(1) : '—' }
      ];
      return '<div class="card info-box stack">' + head +
        '<h3>🎤 Питч инвестору: ' + esc(inv.n) + '</h3><p class="small t2">' + esc(inv.d) + '. Выбери 3 подходящие метрики (' + ms.picks.length + '/3) и главный аргумент:</p>' +
        '<div class="grid3">' + mets.map(function (x) {
          var on = ms.picks.indexOf(x.id) >= 0;
          return '<button class="opt-btn' + (on ? ' chosen' : '') + '" data-a="pitchPick" data-k="' + x.id + '"><b>' + esc(x.n) + '</b><span class="num xs">' + esc(x.v) + '</span></button>';
        }).join('') + '</div>' +
        '<div class="opt-list">' + meta.args.map(function (a) {
          return '<button class="opt-btn' + (ms.arg === a.k ? ' chosen' : '') + '" data-a="pitchArg" data-k="' + a.k + '">' + esc(a.t) + '</button>';
        }).join('') + '</div>' +
        '<button class="btn primary" data-a="pitchSubmit" ' + (ms.picks.length === 3 && ms.arg ? '' : 'disabled') + '>Выступить перед инвестором →</button>' +
        '</div>';
    }

    if (m.type === 'interview') {
      if (!ms.qs) {
        ms.qs = meta.interviewQuestions.slice(0, 5).map(function (q) {
          var arr = [{ t: q[0], v: 1 }, { t: q[1], v: 0 }, { t: q[2], v: 0.2 }];
          arr.sort(function () { return Math.random() - 0.5; });
          return arr;
        });
      }
      var sObj = g.market.segs[m.seg || 0] || g.market.segs[0];
      if (ms.ans.length >= 5) {
        var score = ms.ans.reduce(function (a, ansIdx, i) { return a + ms.qs[i][ansIdx].v; }, 0) / 5;
        return '<div class="card info-box stack">' + head +
          '<h3>🗣 Интервью завершено!</h3><p class="small t2">Качество вопросов: <b>' + Math.round(score * 100) + '%</b>. Хорошие вопросы — открытые, без подсказок клиенту.</p>' +
          '<button class="btn primary" data-a="ivSubmit" data-score="' + score + '">Записать выводы</button></div>';
      }
      var curQ = ms.qs[ms.ans.length];
      return '<div class="card info-box stack">' + head +
        '<h3>🗣 Интервью: «' + esc(sObj.n) + '»</h3>' +
        '<p class="small t2">Вопрос ' + (ms.ans.length + 1) + ' из 5. Выбирай вопрос про прошлый опыт клиента, а не наводящий!</p>' +
        '<div class="opt-list">' + curQ.map(function (q, i) {
          return '<button class="opt-btn" data-a="ivPick" data-i="' + i + '">' + esc(q.t) + '</button>';
        }).join('') + '</div></div>';
    }

    if (m.type === 'ab' && m.abPreview) {
      var ab = m.abPreview;
      return '<div class="card info-box stack">' + head +
        '<h3>🧪 A/B-тест: «' + esc(ab.card.t) + '»</h3>' +
        '<div class="grid2"><div class="kpi"><div class="label">Вариант A (старый)</div><div class="kpi-val">' + ab.cA + ' / ' + ab.nA + '</div></div>' +
        '<div class="kpi"><div class="label">Вариант B (новый)</div><div class="kpi-val">' + ab.cB + ' / ' + ab.nA + '</div></div></div>' +
        '<div class="row">' + [['A', 'A лучше'], ['B', 'B лучше'], ['0', 'Разницы почти нет']].map(function (x) {
          return '<button class="btn sm' + (ms.guess === x[0] ? ' on' : '') + '" data-a="abGuess" data-k="' + x[0] + '">' + x[1] + '</button>';
        }).join('') + '</div>' +
        '<label class="field"><span class="label">Трафик на B: ' + Math.round(ms.split * 100) + '% (50% — точнее всего)</span><input type="range" min="0.1" max="0.9" step="0.1" value="' + ms.split + '" data-in="abSplit"></label>' +
        '<button class="btn primary" data-a="abSubmit" ' + (ms.guess ? '' : 'disabled') + '>Подвести итог теста</button>' +
        '</div>';
    }

    if (m.type === 'prio') {
      var cap = 12;
      var used = ms.sel.reduce(function (a, i) { return a + m.tasks[i].c; }, 0);
      var val = ms.sel.reduce(function (a, i) { return a + m.tasks[i].v; }, 0);
      return '<div class="card info-box stack">' + head +
        '<h3>⚡ Спринт-головоломка (ёмкость ' + cap + ')</h3>' +
        '<p class="small t2">Набери максимум ценности, не превысив ' + cap + ' очков усилий!</p>' +
        '<div class="grid3">' + m.tasks.map(function (t, i) {
          var on = ms.sel.indexOf(i) >= 0;
          return '<button class="opt-btn' + (on ? ' chosen' : '') + '" data-a="prioPick" data-i="' + i + '"><b>' + esc(t.n) + '</b><span class="xs t2">польза ' + t.v + ' · силы ' + t.c + '</span></button>';
        }).join('') + '</div>' +
        '<div class="row between"><span class="num">Силы: <b class="' + (used > cap ? 'bad' : 'good') + '">' + used + '/' + cap + '</b> · Польза: <b>' + val + '</b></span>' +
        '<button class="btn primary" data-a="prioSubmit" ' + (used <= cap && ms.sel.length ? '' : 'disabled') + '>Утвердить спринт</button></div>' +
        '</div>';
    }

    if (m.type === 'crisis') {
      if (ms.ans.length >= m.steps.length) {
        return '<div class="card bad-box stack">' + head +
          '<h3>🚨 Решения штаба приняты!</h3>' +
          '<button class="btn primary" data-a="crisisSubmit">Применить и вернуться</button></div>';
      }
      var st = m.steps[ms.ans.length];
      return '<div class="card bad-box stack">' + head +
        '<h3>🚨 Кризисный штаб (' + (ms.ans.length + 1) + '/' + m.steps.length + ')</h3>' +
        '<p class="t2"><b>' + esc(st.t) + '</b></p>' +
        '<div class="opt-list">' + st.opts.map(function (o, i) {
          return '<button class="opt-btn" data-a="crisisPick" data-i="' + i + '">' + esc(o.t) + '</button>';
        }).join('') + '</div></div>';
    }

    return '';
  }

  global.PSViews = {
    viewHome: viewHome,
    viewSetup: viewSetup,
    viewLobby: viewLobby,
    viewGame: viewGame,
    viewModal: viewModal,
    calcSpend: calcSpend,
    calcCapUsage: calcCapUsage
  };
})(window);
