(function () {
  'use strict';

  var C = window.PSCharts;
  var V = window.PSViews;
  var appEl = document.getElementById('app');

  var S = {
    screen: 'home',
    meta: null,
    room: null,
    dec: null,
    tab: 'news',
    sort: 'smart',
    modal: null,
    pickSlot: null,
    joinName: '',
    joinProd: '',
    joinCodeInput: '',
    savedSession: loadSavedSession(),
    clockOffset: 0,
    miniState: newMiniState(),
    setup: {
      mode: 'online',
      industryId: 'games',
      presetId: 'p20',
      difficulty: 'medium',
      maxPlayers: 4,
      fillAi: true,
      timers: false,
      scenario: '',
      mentor: 'anna',
      playerName: 'Квантум',
      productName: 'Пульс',
      showAllInds: false
    }
  };

  var pollAbort = null;
  var pollActiveCode = null;
  var draftTimer = null;
  var toastTimer = null;

  function newMiniState() {
    return { picks: [], arg: null, ans: [], sel: [], split: 0.5, guess: null, qs: null };
  }

  function lsGet(k) {
    try { return localStorage.getItem(k); } catch (e) { return null; }
  }
  function lsSet(k, v) {
    try { if (v == null) localStorage.removeItem(k); else localStorage.setItem(k, v); } catch (e) {}
  }

  function loadSavedSession() {
    try {
      var raw = lsGet('psim.session');
      return raw ? JSON.parse(raw) : null;
    } catch (e) { return null; }
  }

  function saveRoomAuth(code, playerToken, hostToken, name) {
    var key = 'psim.room.' + code;
    var cur = {};
    try { cur = JSON.parse(lsGet(key) || '{}'); } catch (e) {}
    if (playerToken !== undefined) cur.playerToken = playerToken;
    if (hostToken !== undefined) cur.hostToken = hostToken;
    if (name !== undefined) cur.name = name;
    lsSet(key, JSON.stringify(cur));
    var sess = { code: code, name: cur.name || name || '' };
    lsSet('psim.session', JSON.stringify(sess));
    S.savedSession = sess;
  }

  function getRoomAuth(code) {
    try { return JSON.parse(lsGet('psim.room.' + code) || '{}'); } catch (e) { return {}; }
  }

  function toast(msg) {
    var existing = document.getElementById('psim-toast');
    if (existing) existing.remove();
    var div = document.createElement('div');
    div.id = 'psim-toast';
    div.className = 'toast';
    div.textContent = msg;
    document.body.appendChild(div);
    clearTimeout(toastTimer);
    toastTimer = setTimeout(function () { div.remove(); }, 3400);
  }

  function api(url, opts) {
    opts = opts || {};
    var headers = Object.assign({ 'Content-Type': 'application/json' }, opts.headers || {});
    return fetch(url, {
      method: opts.method || 'GET',
      headers: headers,
      body: opts.body ? JSON.stringify(opts.body) : undefined,
      signal: opts.signal
    }).then(function (r) {
      return r.json().then(function (data) {
        return { status: r.status, data: data };
      });
    });
  }

  function authHeaders(code) {
    var a = getRoomAuth(code);
    var h = {};
    if (a.playerToken) h['X-Player-Token'] = a.playerToken;
    if (a.hostToken) h['X-Host-Token'] = a.hostToken;
    return h;
  }

  function randomNames() {
    var cw = S.meta.companyWords;
    var pw = S.meta.productWords;
    S.joinName = cw[Math.floor(Math.random() * cw.length)];
    S.joinProd = pw[Math.floor(Math.random() * pw.length)];
  }

  function syncDraftFromRoom(room) {
    if (!room || !room.game || !room.game.me) {
      S.dec = null;
      return;
    }
    var prevKey = S.room && S.room.game ? (S.room.game.round + ':' + S.room.phaseMode) : null;
    var nextKey = room.game.round + ':' + room.phaseMode;
    if (!S.dec || prevKey !== nextKey) {
      S.dec = JSON.parse(JSON.stringify(room.game.me.dec || {}));
      S.miniState = newMiniState();
      if (prevKey && prevKey.split(':')[0] !== String(room.game.round)) {
        S.tab = 'news';
        S.modal = null;
      }
    }
  }

  function applyRoomState(room) {
    var prevStatus = S.room ? S.room.status : null;
    var prevMode = S.room ? S.room.phaseMode : null;
    var prevRound = S.room && S.room.game ? S.room.game.round : null;

    if (room.serverTime) {
      S.clockOffset = room.serverTime - Math.floor(Date.now() / 1000);
    }

    syncDraftFromRoom(room);
    S.room = room;
    S.screen = room.status === 'lobby' ? 'lobby' : 'game';

    if (room.game && room.game.me && prevRound && room.game.round !== prevRound) {
      S.tab = 'news';
      S.modal = null;
    }
    if (prevStatus === 'lobby' && room.status === 'playing') {
      S.tab = 'news';
      toast('Игра началась!');
    }
    if (prevMode === 'plan' && room.phaseMode === 'retro') {
      S.modal = null;
    }

    render();
  }

  function openRoom(code) {
    code = String(code || '').trim().toUpperCase();
    if (!code) return toast('Введите код комнаты');
    stopPolling();
    api('/api/rooms/' + encodeURIComponent(code) + '/state', { headers: authHeaders(code) }).then(function (res) {
      if (!res.data || !res.data.ok) {
        toast((res.data && res.data.error) || 'Комната не найдена');
        if (S.savedSession && S.savedSession.code === code) {
          lsSet('psim.session', null);
          S.savedSession = null;
        }
        S.screen = 'home';
        render();
        return;
      }
      var url = new URL(window.location.href);
      url.searchParams.set('room', code);
      window.history.replaceState({}, '', url.toString());
      if (!S.joinName) randomNames();
      applyRoomState(res.data.state);
      startPolling(code);
    }).catch(function () {
      toast('Не удалось подключиться к серверу');
    });
  }

  function startPolling(code) {
    stopPolling();
    pollActiveCode = code;
    function tick() {
      if (pollActiveCode !== code) return;
      var v = S.room ? S.room.version : 0;
      pollAbort = new AbortController();
      api('/api/rooms/' + encodeURIComponent(code) + '/state?v=' + v, {
        headers: authHeaders(code),
        signal: pollAbort.signal
      }).then(function (res) {
        if (pollActiveCode !== code) return;
        if (res.data && res.data.ok && res.data.state) {
          if (!S.room || res.data.state.version !== S.room.version) {
            applyRoomState(res.data.state);
          }
        }
        setTimeout(tick, 250);
      }).catch(function (err) {
        if (err && err.name === 'AbortError') return;
        if (pollActiveCode === code) setTimeout(tick, 1500);
      });
    }
    setTimeout(tick, 250);
  }

  function stopPolling() {
    pollActiveCode = null;
    if (pollAbort) {
      pollAbort.abort();
      pollAbort = null;
    }
  }

  function sendAction(payload, onOk) {
    var code = S.room.code;
    api('/api/rooms/' + encodeURIComponent(code) + '/action', {
      method: 'POST',
      headers: authHeaders(code),
      body: payload
    }).then(function (res) {
      if (!res.data || !res.data.ok) {
        toast((res.data && res.data.error) || 'Не удалось выполнить действие');
        if (res.data && res.data.goto) {
          if (res.data.goto === 'case') S.modal = 'case';
          else S.tab = res.data.goto;
          render();
        }
        return;
      }
      if (res.data.state) applyRoomState(res.data.state);
      if (onOk) onOk(res.data.state);
    }).catch(function () {
      toast('Ошибка связи с сервером');
    });
  }

  function queueDraftSave() {
    if (!S.room || S.room.phaseMode !== 'plan' || !S.dec) return;
    clearTimeout(draftTimer);
    draftTimer = setTimeout(function () {
      var code = S.room.code;
      api('/api/rooms/' + encodeURIComponent(code) + '/action', {
        method: 'POST',
        headers: authHeaders(code),
        body: { type: 'update_draft', dec: S.dec }
      }).catch(function () {});
    }, 300);
  }

  function render() {
    if (!S.meta) return;
    C.resetCharts();
    var html = '';
    if (S.screen === 'home') html = V.viewHome(S);
    else if (S.screen === 'setup') html = V.viewSetup(S);
    else if (S.screen === 'lobby') html = V.viewLobby(S);
    else if (S.screen === 'game') html = V.viewGame(S);

    if (S.modal) html += V.viewModal(S);
    appEl.innerHTML = html;
    C.bindCharts();
  }

  setInterval(function () {
    var el = document.getElementById('live-timer');
    if (!el || !S.room || !S.room.phaseDeadline) return;
    var left = Math.max(0, S.room.phaseDeadline - Math.floor(Date.now() / 1000) + (S.clockOffset || 0));
    var mins = Math.floor(left / 60);
    var secs = String(left % 60).padStart(2, '0');
    el.textContent = '⏱ ' + mins + ':' + secs;
    el.classList.toggle('low', left <= 15);
  }, 1000);

  // ---------- ACTIONS ----------
  var A = {};

  A.goHome = function () {
    stopPolling();
    S.room = null;
    S.dec = null;
    S.modal = null;
    S.screen = 'home';
    var url = new URL(window.location.href);
    url.searchParams.delete('room');
    window.history.replaceState({}, '', url.toString());
    render();
  };

  A.exitRoom = function () {
    A.goHome();
  };

  A.resumeSession = function () {
    if (S.savedSession && S.savedSession.code) openRoom(S.savedSession.code);
  };

  A.clearSession = function () {
    lsSet('psim.session', null);
    S.savedSession = null;
    render();
  };

  A.goSetup = function (d) {
    S.setup.mode = d.mode || 'online';
    randomNames();
    S.setup.playerName = S.joinName;
    S.setup.productName = S.joinProd;
    S.screen = 'setup';
    render();
    window.scrollTo(0, 0);
  };

  A.setSetup = function (d) {
    S.setup[d.k] = d.v || '';
    render();
  };

  A.setSetupNum = function (d) {
    S.setup[d.k] = Number(d.v);
    render();
  };

  A.toggleSetup = function (d, el) {
    S.setup[d.k] = !!el.checked;
  };

  A.toggleAllInds = function () {
    S.setup.showAllInds = !S.setup.showAllInds;
    render();
  };

  A.quickSolo = function () {
    randomNames();
    api('/api/rooms', {
      method: 'POST',
      body: {
        solo: true,
        industryId: 'random',
        presetId: 'p20',
        difficulty: 'medium',
        playerName: S.joinName,
        productName: S.joinProd
      }
    }).then(function (res) {
      if (!res.data || !res.data.ok) return toast('Ошибка создания игры');
      saveRoomAuth(res.data.code, res.data.playerToken, res.data.hostToken, S.joinName);
      openRoom(res.data.code);
    });
  };

  A.submitSetup = function () {
    var st = S.setup;
    var body = {
      solo: st.mode === 'solo',
      industryId: st.industryId,
      presetId: st.presetId,
      difficulty: st.difficulty,
      maxPlayers: st.maxPlayers,
      fillAi: st.fillAi,
      timers: st.timers,
      scenario: st.scenario || null,
      mentor: st.mentor,
      playerName: st.playerName,
      productName: st.productName
    };
    api('/api/rooms', { method: 'POST', body: body }).then(function (res) {
      if (!res.data || !res.data.ok) return toast((res.data && res.data.error) || 'Ошибка создания комнаты');
      saveRoomAuth(res.data.code, res.data.playerToken, res.data.hostToken, st.solo ? st.playerName : undefined);
      openRoom(res.data.code);
    });
  };

  A.joinByCode = function () {
    var inp = document.getElementById('join-code-input');
    openRoom(inp ? inp.value : S.joinCodeInput);
  };

  A.copyRoomLink = function (d) {
    var url = d.url;
    if (navigator.clipboard && navigator.clipboard.writeText) {
      navigator.clipboard.writeText(url).then(function () {
        toast('Ссылка скопирована! Отправь её участникам.');
      }).catch(function () {
        toast('Код комнаты: ' + S.room.code);
      });
    } else {
      toast('Ссылка: ' + url);
    }
  };

  A.pickSlot = function (d) {
    S.pickSlot = Number(d.slot);
    if (!S.joinName) randomNames();
    render();
  };

  A.cancelPickSlot = function () {
    S.pickSlot = null;
    render();
  };

  A.rerollNames = function () {
    randomNames();
    render();
  };

  A.confirmSlot = function (d) {
    var slot = Number(d.slot);
    var co = document.getElementById('join-co-name');
    var pr = document.getElementById('join-pr-name');
    var name = (co && co.value.trim()) || S.joinName || ('Команда ' + slot);
    var prod = (pr && pr.value.trim()) || S.joinProd || 'Продукт';
    var code = S.room.code;
    api('/api/rooms/' + encodeURIComponent(code) + '/join', {
      method: 'POST',
      headers: authHeaders(code),
      body: { slot: slot, name: name, product: prod }
    }).then(function (res) {
      if (!res.data || !res.data.ok) return toast((res.data && res.data.error) || 'Не удалось занять место');
      S.pickSlot = null;
      saveRoomAuth(code, res.data.playerToken, undefined, name);
      openRoom(code);
    });
  };

  A.leaveSlot = function () {
    var code = S.room.code;
    api('/api/rooms/' + encodeURIComponent(code) + '/leave', {
      method: 'POST',
      headers: authHeaders(code),
      body: {}
    }).then(function () {
      var auth = getRoomAuth(code);
      saveRoomAuth(code, null, auth.hostToken, null);
      openRoom(code);
    });
  };

  A.startOnlineGame = function () {
    var code = S.room.code;
    api('/api/rooms/' + encodeURIComponent(code) + '/start', {
      method: 'POST',
      headers: authHeaders(code),
      body: {}
    }).then(function (res) {
      if (!res.data || !res.data.ok) return toast((res.data && res.data.error) || 'Не удалось начать');
      openRoom(code);
    });
  };

  A.setTab = function (d) {
    S.tab = d.tab;
    render();
    window.scrollTo(0, 0);
  };

  A.setSort = function (d) {
    S.sort = d.k;
    render();
  };

  A.chooseInbox = function (d) {
    sendAction({ type: 'choose_inbox', itemId: d.id, optionIndex: Number(d.i) });
  };

  A.chooseCase = function (d) {
    sendAction({ type: 'choose_case', optionIndex: Number(d.i) });
  };

  A.toggleCard = function (d) {
    S.dec.plan = S.dec.plan || [];
    var idx = S.dec.plan.findIndex(function (p) { return p.id === d.id; });
    if (idx >= 0) {
      S.dec.plan.splice(idx, 1);
    } else {
      var trial = Object.assign({}, S.dec, { plan: S.dec.plan.concat([{ id: d.id, fast: false }]) });
      var chk = V.calcCapUsage(S.meta, S.room.game, trial);
      if (!chk.ok) return toast('Не хватает сил команды: ' + chk.errs[0]);
      S.dec.plan = trial.plan;
    }
    queueDraftSave();
    render();
  };

  A.toggleFast = function (d, el) {
    (S.dec.plan || []).forEach(function (p) { if (p.id === d.id) p.fast = !!el.checked; });
    queueDraftSave();
    render();
  };

  A.toggleOvertime = function (_d, el) {
    S.dec.overtime = !!el.checked;
    queueDraftSave();
    render();
  };

  A.cancelActive = function (d) {
    sendAction({ type: 'cancel_active_card', cardId: d.id });
  };

  A.toggleInterview = function (d) {
    var hasIv = (S.dec.research || []).some(function (r) { return r.type === 'interview'; });
    sendAction({ type: 'start_interview', seg: Number(d.seg || 0), cancel: hasIv });
  };

  A.toggleResearch = function (d) {
    var k = d.k;
    if (k === 'interview') {
      var hasIv = (S.dec.research || []).some(function (r) { return r.type === 'interview'; });
      var se = document.getElementById('iv-seg-sel');
      sendAction({ type: 'start_interview', seg: se ? Number(se.value) : 0, cancel: hasIv });
      return;
    }
    S.dec.research = S.dec.research || [];
    var idx = S.dec.research.findIndex(function (r) { return r.type === k; });
    if (idx >= 0) {
      S.dec.research.splice(idx, 1);
    } else {
      var item = { type: k };
      if (k === 'ab') {
        var sel = document.getElementById('ab-card-sel');
        if (!sel || !sel.value) return toast('Нет подходящей карточки для A/B-теста');
        item.card = sel.value;
      }
      var trial = Object.assign({}, S.dec, { research: S.dec.research.concat([item]) });
      var chk = V.calcCapUsage(S.meta, S.room.game, trial);
      if (!chk.ok) return toast('Не хватает сил аналитика/дизайнера: ' + chk.errs[0]);
      S.dec.research = trial.research;
    }
    queueDraftSave();
    render();
  };

  A.hireRole = function (d) {
    var me = S.room.game.me;
    S.dec.hire = S.dec.hire || [];
    var totalAfter = me.team.length + S.dec.hire.length - (S.dec.fire || []).length;
    if (totalAfter >= S.meta.cfg.maxTeam) return toast('В команде не может быть больше ' + S.meta.cfg.maxTeam + ' человек');
    S.dec.hire.push(d.k);
    queueDraftSave();
    render();
  };

  A.unhire = function (d) {
    S.dec.hire.splice(Number(d.i), 1);
    queueDraftSave();
    render();
  };

  A.toggleFire = function (d) {
    S.dec.fire = S.dec.fire || [];
    var idx = S.dec.fire.indexOf(d.id);
    if (idx >= 0) S.dec.fire.splice(idx, 1);
    else {
      var me = S.room.game.me;
      var totalAfter = me.team.length + (S.dec.hire || []).length - (S.dec.fire.length + 1);
      if (totalAfter < S.meta.cfg.minTeam) return toast('В команде должно остаться хотя бы ' + S.meta.cfg.minTeam + ' человека');
      S.dec.fire.push(d.id);
    }
    queueDraftSave();
    render();
  };

  A.stepPrice = function (d) {
    S.dec.price = Math.max(0.5, Math.round((Number(S.dec.price) + Number(d.d)) * 10) / 10);
    queueDraftSave();
    render();
  };

  A.stepUnits = function (d) {
    var me = S.room.game.me;
    var nv = (S.dec.units || 0) + Number(d.d);
    if (me.units + nv < 1) return;
    S.dec.units = nv;
    queueDraftSave();
    render();
  };

  A.toggleTiers = function (_d, el) { S.dec.tiers = !!el.checked; queueDraftSave(); render(); };
  A.toggleBet = function (_d, el) { S.dec.bet = !!el.checked; queueDraftSave(); render(); };
  A.toggleEnter = function (_d, el) { S.dec.enter = !!el.checked; queueDraftSave(); render(); };

  A.launchMonth = function () {
    var me = S.room.game.me;
    var unread = me.inbox.some(function (x) { return x.req && !x.done; });
    if (unread) {
      S.tab = 'news';
      render();
      return toast('Сначала ответь на вопросы во вкладке «Новости»');
    }
    var capCheck = V.calcCapUsage(S.meta, S.room.game, S.dec);
    if (!capCheck.ok) {
      S.tab = 'product';
      render();
      return toast(capCheck.errs[0]);
    }
    var pendingCase = (me.caseItem && !me.caseItem.done) || (me.mini && (!me.mini.done || me.mini.awaitAccept));
    if (pendingCase) {
      S.modal = 'case';
      render();
      return;
    }
    sendAction({ type: 'submit_turn', dec: S.dec });
  };

  A.finishLaunchAfterCase = function () {
    S.modal = null;
    sendAction({ type: 'submit_turn', dec: S.dec });
  };

  A.miniSkip = function () {
    var me = S.room.game.me;
    if (me.mini && me.mini.awaitAccept) sendAction({ type: 'mini_accept_pitch', accept: false });
    else sendAction({ type: 'mini_submit', payload: { skip: true } });
  };

  A.pitchPick = function (d) {
    var i = S.miniState.picks.indexOf(d.k);
    if (i >= 0) S.miniState.picks.splice(i, 1);
    else if (S.miniState.picks.length < 3) S.miniState.picks.push(d.k);
    render();
  };
  A.pitchArg = function (d) { S.miniState.arg = d.k; render(); };
  A.pitchSubmit = function () {
    sendAction({ type: 'mini_submit', payload: { picks: S.miniState.picks, arg: S.miniState.arg } });
  };
  A.pitchAccept = function (d) {
    sendAction({ type: 'mini_accept_pitch', accept: d.v === '1' });
  };

  A.ivPick = function (d) { S.miniState.ans.push(Number(d.i)); render(); };
  A.ivSubmit = function (d) {
    sendAction({ type: 'mini_submit', payload: { score: Number(d.score), seg: S.room.game.me.mini.seg || 0 } });
  };

  A.abGuess = function (d) { S.miniState.guess = d.k; render(); };
  A.abSubmit = function () {
    var ab = S.room.game.me.mini.abPreview;
    var diff = Math.abs(ab.cB - ab.cA) / Math.max(1, ab.cA);
    var truth = diff < 0.05 ? '0' : (ab.cB > ab.cA ? 'B' : 'A');
    var acc = (S.miniState.guess === truth ? 0.6 : 0.2) + 0.4 * (1 - Math.abs(S.miniState.split - 0.5) * 2);
    sendAction({ type: 'mini_submit', payload: { acc: acc } });
  };

  A.prioPick = function (d) {
    var idx = Number(d.i);
    var pos = S.miniState.sel.indexOf(idx);
    if (pos >= 0) S.miniState.sel.splice(pos, 1);
    else S.miniState.sel.push(idx);
    render();
  };
  A.prioSubmit = function () {
    var tasks = S.room.game.me.mini.tasks;
    var val = S.miniState.sel.reduce(function (a, i) { return a + tasks[i].v; }, 0);
    var best = 0;
    for (var m = 0; m < (1 << tasks.length); m++) {
      var v = 0; var w = 0;
      for (var i = 0; i < tasks.length; i++) if (m & (1 << i)) { v += tasks[i].v; w += tasks[i].c; }
      if (w <= 12 && v > best) best = v;
    }
    sendAction({ type: 'mini_submit', payload: { score: best ? val / best : 1 } });
  };

  A.crisisPick = function (d) { S.miniState.ans.push(Number(d.i)); render(); };
  A.crisisSubmit = function () { sendAction({ type: 'mini_submit', payload: { choices: S.miniState.ans } }); };

  A.pickConclusion = function (d) {
    sendAction({ type: 'choose_conclusion', index: Number(d.i) });
  };

  A.nextRound = function () {
    sendAction({ type: 'next_round' });
  };

  A.forceAdvance = function () {
    sendAction({ type: 'force_advance' });
  };

  A.spectateAll = function () {
    sendAction({ type: 'spectate_step', all: true });
  };

  A.openGlossary = function () { S.modal = 'glossary'; render(); };
  A.openAnalytics = function () { S.modal = 'analytics'; render(); };
  A.closeModal = function () { S.modal = null; render(); };
  A.modalBg = function (_d, el, e) { if (e.target === el) { S.modal = null; render(); } };

  // ---------- INPUTS ----------
  var IN = {};
  IN.setupName = function (el) { S.setup.playerName = el.value; };
  IN.setupProd = function (el) { S.setup.productName = el.value; };
  IN.price = function (el, full) {
    var v = parseFloat(String(el.value).replace(',', '.'));
    if (!(v > 0)) return;
    S.dec.price = Math.round(v * 10) / 10;
    queueDraftSave();
    if (full) render();
  };
  IN.discount = function (el, full) { S.dec.discount = Number(el.value); queueDraftSave(); if (full) render(); };
  IN.channel = function (el, full) {
    S.dec.ch = S.dec.ch || {};
    S.dec.ch[el.dataset.k] = Number(el.value);
    queueDraftSave();
    if (full) render();
    else {
      var valEl = el.parentElement && el.parentElement.querySelector('b.num');
      if (valEl) valEl.textContent = C.fmt(el.value);
    }
  };
  IN.buy = function (el) { S.dec.buy = Math.max(0, Math.round(Number(el.value) || 0)); queueDraftSave(); render(); };
  IN.bid = function (el) {
    S.dec.bids = S.dec.bids || {};
    S.dec.bids[el.dataset.k] = Math.max(0, Math.round(Number(el.value) || 0));
    queueDraftSave();
    render();
  };
  IN.loan = function (el, full) { S.dec.loan = Number(el.value); queueDraftSave(); if (full) render(); };
  IN.repay = function (el, full) { S.dec.repay = Number(el.value); queueDraftSave(); if (full) render(); };
  IN.abSplit = function (el, full) { S.miniState.split = Number(el.value); if (full) render(); };

  // ---------- EVENTS ----------
  appEl.addEventListener('click', function (e) {
    var t = e.target.closest('[data-a]');
    if (!t || t.tagName === 'SELECT') return;
    if (t.tagName === 'INPUT' && (t.type === 'checkbox' || t.type === 'radio')) return;
    var fn = A[t.dataset.a];
    if (fn) fn(t.dataset, t, e);
  });

  appEl.addEventListener('change', function (e) {
    var t = e.target;
    if (!t.dataset) return;
    if (t.dataset.a && A[t.dataset.a] && (t.type === 'checkbox' || t.type === 'radio' || t.tagName === 'SELECT')) {
      A[t.dataset.a](t.dataset, t, e);
      return;
    }
    if (t.dataset.in && IN[t.dataset.in]) IN[t.dataset.in](t, true);
  });

  appEl.addEventListener('input', function (e) {
    var t = e.target;
    if (t.dataset && t.dataset.in && IN[t.dataset.in]) {
      if (t.type === 'range' || t.dataset.in === 'setupName' || t.dataset.in === 'setupProd') {
        IN[t.dataset.in](t, false);
      }
    }
  });

  document.addEventListener('keydown', function (e) {
    if (e.key === 'Escape' && S.modal) { S.modal = null; render(); }
    if (e.key === 'Enter' && e.target && e.target.id === 'join-code-input') { A.joinByCode(); }
  });

  // ---------- BOOT ----------
  api('/api/meta').then(function (res) {
    S.meta = res.data;
    var params = new URLSearchParams(window.location.search);
    var roomParam = params.get('room');
    if (roomParam) {
      openRoom(roomParam);
    } else {
      render();
    }
  }).catch(function () {
    appEl.innerHTML = '<div class="boot-screen"><h2>Ошибка подключения</h2><p class="muted">Проверьте, запущен ли сервер игры.</p></div>';
  });
})();
