# frozen_string_literal: true

require 'json'

module ProductSim
  module Engine
    MASK32 = 0xffffffff
    MONTHS = %w[январь февраль март апрель май июнь июль август сентябрь октябрь ноябрь декабрь].freeze
    SPAN = {
      'q' => 10.0, 'u' => 8.0, 'conv' => 0.08, 'churn' => 0.08, 'arpu' => 0.1,
      'cogs' => 0.08, 'brand' => 8.0, 'td' => 15.0, 'fit' => 0.3, 'capx' => 0.2, 'reach' => 0.12
    }.freeze
    METRIC_N = {
      'q' => 'качество', 'u' => 'удобство', 'conv' => 'конверсия', 'churn' => 'снижение оттока',
      'arpu' => 'доход с клиента', 'cogs' => 'снижение издержек', 'brand' => 'бренд',
      'td' => 'бардак в коде', 'fit' => 'попадание в сегмент', 'capx' => 'мощность', 'reach' => 'охват'
    }.freeze
    CAT = {
      'price' => 'Ценообразование', 'aw' => 'Маркетинг', 'q' => 'Качество продукта',
      'u' => 'Удобство', 'brand' => 'Бренд', 'fit' => 'Работа с сегментами',
      'churn' => 'Удержание', 'cap' => 'Мощности и запасы', 'cash' => 'Финансы'
    }.freeze
    MODK = %w[churn conv reach adcost cogs demand cap].freeze

    def self.data
      @data ||= JSON.parse(File.read(File.join(__dir__, 'data.json'), encoding: 'UTF-8'))
    end

    def self.cfg
      data['cfg']
    end

    # ---------- утилиты ----------
    def self.clamp(v, a, b)
      v < a ? a : (v > b ? b : v)
    end

    def self.imul32(a, b)
      ((a & MASK32) * (b & MASK32)) & MASK32
    end

    def self.rand_f(g)
      t = (g['rs'] + 0x6D2B79F5) & MASK32
      g['rs'] = t
      t = imul32(t ^ (t >> 15), t | 1)
      t = (t ^ ((t + imul32(t ^ (t >> 7), t | 61)) & MASK32)) & MASK32
      ((t ^ (t >> 14)) & MASK32) / 4294967296.0
    end

    def self.ri(g, a, b)
      a + (rand_f(g) * (b - a + 1)).floor
    end

    def self.pick(g, arr)
      return nil if arr.nil? || arr.empty?
      arr[(rand_f(g) * arr.length).floor]
    end

    def self.shuffle(g, arr)
      a = arr.dup
      (a.length - 1).downto(1) do |i|
        j = (rand_f(g) * (i + 1)).floor
        a[i], a[j] = a[j], a[i]
      end
      a
    end

    def self.hash_f(s)
      h = 2166136261
      s.to_s.each_codepoint do |cp|
        h ^= cp
        h = imul32(h, 16777619)
      end
      ((h & MASK32) % 100000) / 100000.0
    end

    def self.sum(arr)
      return 0.0 if arr.nil? || arr.empty?
      s = 0.0
      if block_given?
        arr.each_with_index { |x, i| s += yield(x, i).to_f }
      else
        arr.each { |x| s += x.to_f }
      end
      s
    end

    def self.fmt(v)
      n = v.round
      s = n.abs.to_s.reverse.gsub(/(\d{3})(?=\d)/, "\\1\u202F").reverse
      (n < 0 ? '−' : '') + s
    end

    def self.pct(v, d = 0)
      format("%.#{d}f", v.to_f * 100).tr('.', ',') + '%'
    end

    def self.clone_obj(o)
      JSON.parse(JSON.generate(o))
    end

    def self.ind_of(g)
      data['industries'].find { |x| x['id'] == g['ind'] } || data['industries'][0]
    end

    def self.params(g)
      ind = ind_of(g)
      base = data['types'][ind['t']]
      p = clone_obj(base)
      (ind['p'] || {}).each do |k, v|
        if k == 'unit' && p['unit'].is_a?(Hash) && v.is_a?(Hash)
          p['unit'] = p['unit'].merge(clone_obj(v))
        else
          p[k] = clone_obj(v)
        end
      end
      p['t'] = ind['t']
      p['perOrder'] = 4 if p['t'] == 'inv' && p['perOrder'].nil?
      p
    end

    def self.stage_of(g, r = nil)
      r ||= g['round']
      q = g['N'].to_f / 4.0
      [4, 1 + ((r - 1) / q).floor].min
    end

    def self.month_of(g, r = nil)
      (2 + (r || g['round']) - 1) % 12
    end

    def self.sprint(g, r = nil)
      r ||= g['round']
      tail = [1, (g['N'] / 6.0).round].max
      r > g['N'] - tail ? 1.25 : 1.0
    end

    def self.invest_rounds(g)
      return [] unless g['preset']['invest']
      q = g['N'] / 4.0
      [q.round, (q * 2).round, (q * 3).round].uniq
    end

    def self.alive(g)
      g['companies'].reject { |c| c['dead'] }
    end

    def self.by_id(g, id)
      g['companies'].find { |c| c['id'] == id }
    end

    # ---------- модификаторы ----------
    def self.mod_mul(g, c, k)
      m = 1.0
      list = c ? c['mods'] : g['market']['mods']
      list.each do |item|
        m *= item['v'] if item['k'] == k && item['until'] >= g['round']
      end
      m
    end

    def self.add_mod(g, c, k, v, dur, src = '')
      target = c ? c['mods'] : g['market']['mods']
      target << { 'k' => k, 'v' => v, 'until' => g['round'] + dur - 1, 'src' => src }
    end

    # ---------- создание партии ----------
    def self.new_game(o = {})
      preset = data['presets'].find { |p| p['id'] == o['presetId'] } || data['presets'].find { |p| p['id'] == 'p20' } || data['presets'][1]
      seed = (o['seed'] ? o['seed'].to_i : rand(1_000_000_000)) & MASK32
      seed = 1 if seed == 0
      g = {
        'v' => 3,
        'seed' => seed,
        'rs' => seed,
        'mode' => o['mode'] || 'solo',
        'preset' => clone_obj(preset),
        'N' => preset['rounds'],
        'ind' => o['industryId'] || 'random',
        'diff' => o['difficulty'] || 'medium',
        'round' => 1,
        'phase' => 1,
        'cid' => 1,
        'companies' => [],
        'humans' => [],
        'market' => { 'segs' => [], 'mods' => [], 'events' => [], 'rumors' => [], 'scheduled' => [], 'priceIdx' => 0.0 },
        'used' => { 'events' => [] },
        'feed' => [],
        'auctions' => [],
        'lots' => [],
        'results' => nil,
        'finished' => false,
        'settings' => {
          'timers' => o['timers'] == true,
          'roundSeconds' => (o['roundSeconds'] || 90).to_i,
          'hints' => o['hints'] != false
        },
        'mentor' => o['mentor'] || 'anna',
        'goals' => o['goals'] || [],
        'scenario' => o['scenario'],
        'resolved' => 0,
        'createdAt' => (Time.now.to_f * 1000).to_i
      }
      g['ind'] = pick(g, data['industries'])['id'] if g['ind'] == 'random' || g['ind'].nil? || g['ind'].empty?
      ind = ind_of(g)
      p_info = params(g)
      scale = (ind['scale'] || 1).to_f
      ind['segs'].each_with_index do |s, i|
        g['market']['segs'] << {
          'i' => i, 'n' => s[0], 'job' => s[1],
          'size' => (s[2] * 1000 * scale).round, 'size0' => (s[2] * 1000 * scale).round,
          'p' => s[3], 'q' => s[4], 'u' => s[5], 'b' => s[6],
          'ref' => p_info['ref'] * s[7], 'tier' => s[8], 'aff' => s[9],
          'open' => (i == 0), 'growth' => 0.006 + (i == 3 ? 0.01 : 0.0)
        }
      end

      if g['scenario'] == 'crisis'
        g['market']['mods'] << { 'k' => 'adcost', 'v' => 1.25, 'until' => 999, 'src' => 'Кризисный рынок' }
        g['market']['mods'] << { 'k' => 'demand', 'v' => 0.9, 'until' => 999, 'src' => 'Кризисный рынок' }
      end

      players = (o['players'] && !o['players'].empty?) ? o['players'] : [{ 'name' => 'Моя компания', 'product' => 'Продукт', 'slot' => 1 }]
      players.each_with_index do |pl, i|
        c = mk_company(g, {
          'name' => pl['name'] || "Команда #{i + 1}",
          'product' => pl['product'] || 'Продукт',
          'human' => true,
          'slot' => pl['slot'] || (i + 1),
          'playerId' => pl['playerId'],
          'color' => data['colors'][i % data['colors'].length]
        })
        g['companies'] << c
      end

      profs = data['aiProfiles'].dup
      requested_ai = o['aiCount']
      n_ai = requested_ai.nil? ? [2, 5 - (players.length - 1)].max : requested_ai.to_i
      n_ai = [n_ai, profs.length].min
      n_ai = [n_ai, 0].max
      profs.first(n_ai).each_with_index do |pr, idx|
        c = mk_company(g, {
          'name' => pr['co'],
          'product' => pr['co'],
          'human' => false,
          'strat' => pr['s'],
          'color' => data['colors'][(players.length + idx) % data['colors'].length]
        })
        g['companies'] << c
      end

      g['companies'].each_with_index { |c, i| c['color'] = data['colors'][i % data['colors'].length] }
      g['humans'] = g['companies'].select { |c| c['human'] }.map { |c| c['id'] }

      if g['scenario']
        sc = data['scenarios'].find { |s| s['id'] == g['scenario'] }
        if sc && sc['setup']
          g['companies'].each { |c| apply_scenario(g, c, sc['setup']) if c['human'] }
        end
      end

      prepare_round(g)
      g
    end

    def self.apply_scenario(g, c, s)
      c['cash'] = s['cash'].to_f unless s['cash'].nil?
      take_loan(g, c, s['loan'], cfg['loanRate'], cfg['loanTerm'], true) if s['loan']
      if s['morale']
        c['team'].each { |m| m['morale'] = clamp(m['morale'] + s['morale'], 5, 100) }
      end
      c['td'] = s['td'].to_f unless s['td'].nil?
      c['q'] = s['q'].to_f unless s['q'].nil?
      c['cohorts'][0] = [{ 'r' => 0, 'n' => s['customers'].to_f }] if s['customers']
      if s['team']
        c['team'].pop while c['team'].length > s['team']
      end
    end

    def self.mk_member(g, role, skill = nil)
      tr = pick(g, data['traits'])
      id = g['cid']
      g['cid'] += 1
      {
        'id' => "e#{id}",
        'n' => "#{pick(g, data['firstNames'])} #{pick(g, data['lastInitials'])}",
        'role' => role,
        'skill' => skill || ri(g, 2, 4),
        'morale' => ri(g, 62, 80).to_f,
        'sal' => cfg['salary'][role].to_f,
        'trait' => tr['id'],
        'newbie' => 0,
        'ot' => 0
      }
    end

    def self.start_cust(g)
      p_info = params(g)
      rpc = if p_info['t'] == 'sub'
              p_info['ref']
            elsif p_info['t'] == 'inv'
              p_info['ref'] * p_info['repeat']
            else
              p_info['ref'] * p_info['freq']
            end
      clamp(((9000.0 / rpc / 10.0).round * 10), 150, 1200)
    end

    def self.mk_company(g, o)
      p_info = params(g)
      id = g['cid']
      g['cid'] += 1
      sc = start_cust(g)
      c = {
        'id' => "c#{id}",
        'slot' => o['slot'],
        'playerId' => o['playerId'],
        'name' => o['name'],
        'product' => o['product'],
        'color' => o['color'],
        'human' => !!o['human'],
        'strat' => o['strat'],
        'cash' => cfg['startCash'].to_f,
        'recv' => 0.0,
        'loans' => [],
        'equity' => 100.0,
        'inv' => [],
        'board' => 0,
        'q' => cfg['startQ'].to_f,
        'u' => cfg['startU'].to_f,
        'brand' => cfg['startBrand'].to_f,
        'td' => 10.0,
        'convP' => 0.0,
        'churnP' => 0.0,
        'arpuP' => 0.0,
        'cogsP' => 0.0,
        'capxP' => 0.0,
        'reachP' => 0.0,
        'fit' => [0.0, 0.0, 0.0, 0.0],
        'segOpen' => [true, false, false, false],
        'cohorts' => [[{ 'r' => 0, 'n' => sc.to_f }], [], [], []],
        'price' => (p_info['ref'] * 10.0).round / 10.0,
        'prevPrice' => (p_info['ref'] * 10.0).round / 10.0,
        'discount' => 0.0,
        'tiers' => false,
        'priceMem' => 0.0,
        'units' => (p_info['startUnits'] || 0).to_i,
        'stock' => (p_info['startStock'] || 0).to_f,
        'stockCost' => (p_info['unitCost'] || 0).to_f,
        'pipe' => [],
        'ch' => { 'social' => 2500, 'search' => 0, 'pr' => 0, 'partners' => 0 },
        'carry' => { 'social' => 0.0, 'search' => 0.0, 'pr' => 0.0, 'partners' => 0.0 },
        'team' => [],
        'backlog' => [],
        'active' => [],
        'released' => [],
        'research' => { 'survey' => nil, 'comp' => nil, 'price' => nil, 'pending' => [] },
        'mods' => [],
        'pending' => [],
        'mgmt' => 70.0,
        'bugs' => 0.0,
        'otStreak' => 0,
        'hist' => [],
        'dead' => false,
        'crisis' => 0,
        'deathCause' => nil,
        'dec' => nil,
        'inbox' => [],
        'caseItem' => nil,
        'mini' => nil,
        'bet' => nil,
        'notes' => [],
        'period' => { 'other' => 0.0, 'otherIn' => 0.0, 'inv' => 0.0, 'sever' => 0.0, 'list' => [] },
        'rep' => {
          'timeouts' => 0, 'skips' => 0, 'fires' => 0, 'loans' => 0, 'raised' => 0.0,
          'bets' => [], 'cases' => [], 'conclusions' => [], 'skills' => {},
          'releases' => [], 'hypotheses' => [], 'decisions' => []
        },
        'ai' => { 'bias' => 1.0, 'lastF' => nil, 'mem' => {} },
        'lastResult' => nil,
        'hyp' => nil,
        'usedL' => [],
        'usedS' => [],
        'usedC' => [],
        'queued' => [],
        'knownNeeds' => {}
      }
      %w[dev dev des mkt an].each { |r| c['team'] << mk_member(g, r, 3) }
      ind0 = ind_of(g)
      if p_info['t'] == 'inv'
        c['units'] = 0
        c['stock'] = (sc * p_info['repeat'] * 1.6 + 120).round.to_f
      elsif p_info['t'] == 'cap'
        c['units'] = [1, (sc * p_info['freq'] * ind0['season'][month_of(g, 1)] * 1.3 / p_info['unit']['per']).ceil].max
      else
        c['units'] = [1, (sc * 1.6 / p_info['unit']['per']).ceil].max
      end
      c
    end

    # ---------- команда и ёмкость ----------
    def self.member_cap(_c, m)
      v = 2.0 + m['skill'] * 0.6
      v *= 0.5 if m['newbie'].to_i > 0
      v *= 1.15 if m['trait'] == 'fast'
      v *= 0.9 if m['trait'] == 'perf'
      v * (0.7 + 0.3 * m['morale'] / 100.0)
    end

    def self.role_cap(g, c, overtime)
      cap = { 'dev' => 0.0, 'des' => 0.0, 'mkt' => 0.0, 'an' => 0.0, 'sup' => 0.0 }
      mul = (c['td'] > cfg['techDebtCap'] ? 0.85 : 1.0) * (overtime ? 1.2 : 1.0) * mod_mul(g, c, 'cap')
      c['team'].each { |m| cap[m['role']] += member_cap(c, m) * mul }
      cap.each { |k, v| cap[k] = (v * 10.0).round / 10.0 }
      cap
    end

    def self.total_cap(cap)
      cap.values.inject(0.0, :+)
    end

    def self.card_need(card, fast)
      f = fast ? 0.7 : 1.0
      n = {}
      card['r'].each { |k, v| n[k] = (v * f / card['dur'].to_f * 10.0).round / 10.0 }
      n
    end

    def self.allocate(g, c, dec)
      cap = role_cap(g, c, dec['overtime'])
      left = cap.dup
      need = { 'dev' => 0.0, 'des' => 0.0, 'mkt' => 0.0, 'an' => 0.0, 'sup' => 0.0 }
      paused = []
      fits = lambda do |n|
        n.all? { |r, val| (left[r] || 0.0) + 0.05 >= val }
      end
      take = lambda do |n|
        n.each do |r, val|
          left[r] = (left[r] || 0.0) - val
          need[r] = (need[r] || 0.0) + val
        end
      end
      c['active'].each do |a|
        n = card_need(a['card'], a['fast'])
        if fits.call(n)
          take.call(n)
        else
          paused << a['card']['id']
        end
      end
      over = {}
      add_force = lambda do |n|
        n.each do |r, val|
          need[r] = (need[r] || 0.0) + val
          left[r] = (left[r] || 0.0) - val
          over[r] = true if left[r] < -0.05
        end
      end
      (dec['research'] || []).each do |rs|
        res_def = data['research'][rs['type']]
        add_force.call(res_def['r']) if res_def
      end
      (dec['plan'] || []).each do |p|
        card = c['backlog'].find { |k| k['id'] == p['id'] }
        add_force.call(card_need(card, p['fast'])) if card
      end
      need.each { |r, v| need[r] = (v * 10.0).round / 10.0 }
      { 'cap' => cap, 'need' => need, 'paused' => paused, 'over' => over }
    end

    def self.plan_check(g, c, dec)
      al = allocate(g, c, dec)
      errs = []
      al['over'].each_key do |k|
        role_n = data['roles'][k]['n']
        errs << "#{role_n}: нужно #{format('%.1f', al['need'][k]).tr('.', ',')}, есть #{format('%.1f', al['cap'][k]).tr('.', ',')}"
      end
      { 'ok' => errs.empty?, 'errs' => errs, 'cap' => al['cap'], 'need' => al['need'], 'paused' => al['paused'] }
    end

    def self.release_risk(_g, c, card, fast, overtime)
      avg_mor = sum(c['team']) { |m| m['morale'] } / [1, c['team'].length].max.to_f
      b = card['risk']['bug'] + (fast ? 0.12 : 0.0) + (overtime ? 0.08 : 0.0) +
          (avg_mor < 50 ? (50 - avg_mor) / 120.0 : 0.0) + (c['td'] > 50 ? (c['td'] - 50) / 150.0 : 0.0)
      perf = c['team'].count { |m| m['trait'] == 'perf' && card['r'][m['role']] }
      b -= perf * 0.04
      {
        'bug' => clamp(b, 0.02, 0.85),
        'delay' => clamp(card['risk']['delay'] + (overtime ? -0.03 : 0.0) + (c['td'] > 50 ? 0.08 : 0.0), 0.02, 0.6)
      }
    end

    # ---------- бэклог ----------
    def self.mk_card(g, _c, tpl, src = nil, opts = {})
      segs = g['market']['segs']
      conf = opts['conf'] || ((src == 'Исследование' || src == 'Интервью') ? ri(g, 65, 90) : ri(g, 30, 85))
      lo = tpl['lo'].to_f
      hi = tpl['hi'].to_f
      real = if rand_f(g) < conf / 100.0
               lo + (hi - lo) * rand_f(g)
             elsif rand_f(g) < 0.65
               lo * (rand_f(g) * 0.9 - 0.15)
             else
               hi * (1.0 + rand_f(g) * 0.5)
             end
      cost = tpl['r'].values.inject(0, :+)
      t = tpl['t']
      if tpl['m'] == 'fit'
        t = (tpl['seg'] == 3 ? 'Подготовка к рынку' : 'Под сегмент') + " «#{segs[tpl['seg']]['n']}»"
      end
      id = g['cid']
      g['cid'] += 1
      {
        'id' => "k#{id}",
        'tpl' => tpl['id'],
        't' => t,
        'm' => tpl['m'],
        'seg' => tpl['seg'],
        'lo' => lo,
        'hi' => hi,
        'real' => real,
        'conf' => conf,
        'cost' => cost,
        'dur' => tpl['dur'],
        'r' => clone_obj(tpl['r']),
        'src' => src || pick(g, data['cardSources']),
        'risk' => {
          'delay' => ((0.06 + tpl['dur'] * 0.05) * 100).round / 100.0,
          'bug' => ((0.08 + cost / 13.0 * 0.14) * 100).round / 100.0
        },
        'tested' => false,
        'born' => g['round']
      }
    end

    def self.refill_backlog(g, c)
      p_info = params(g)
      st = stage_of(g)
      target = st == 1 ? 8 : (st == 2 ? 10 : 12)
      c['backlog'] = c['backlog'].select { |k| g['round'] - k['born'] < 8 || k['tested'] }
      have = {}
      (c['backlog'] + c['active'].map { |a| a['card'] }).each { |k| have[k['tpl']] = true }
      pool = shuffle(g, data['cardTpl'].select do |t|
        next false if have[t['id']]
        next false if t['types'] && !t['types'].include?(p_info['t'])
        next false if (t['stage'] || 1) > st
        next false if t['m'] == 'fit' && t['seg'].to_i > 0 && st < 2
        true
      end)
      c['backlog'] << mk_card(g, c, pool.pop) while c['backlog'].length < target && !pool.empty?
    end

    # ---------- эффекты ----------
    def self.apply_fx(g, c, fx, src, target = nil)
      return [] unless fx
      notes = []
      fx.each do |k, v|
        if MODK.include?(k) && v.is_a?(Array)
          add_mod(g, c, k, v[0].to_f, v[1].to_i, src)
          next
        end
        case k
        when 'cash'
          c['cash'] += v.to_f
          if v.to_f < 0
            c['period']['other'] += -v.to_f
          else
            c['period']['otherIn'] += v.to_f
          end
          c['period']['list'] << { 's' => src, 'v' => v.to_f }
        when 'q' then c['q'] = clamp(c['q'] + v.to_f, 5.0, 100.0)
        when 'u' then c['u'] = clamp(c['u'] + v.to_f, 5.0, 100.0)
        when 'brand' then c['brand'] = clamp(c['brand'] + v.to_f, 0.0, 100.0)
        when 'td' then c['td'] = clamp(c['td'] + v.to_f, 0.0, 100.0)
        when 'mgmt' then c['mgmt'] = clamp(c['mgmt'] + v.to_f, 0.0, 100.0)
        when 'morale'
          c['team'].each do |m|
            dv = (v.to_f < 0 && m['trait'] == 'calm') ? v.to_f / 2.0 : v.to_f
            m['morale'] = clamp(m['morale'] + dv, 5.0, 100.0)
          end
        when 'moraleOne'
          target['morale'] = clamp(target['morale'] + v.to_f, 5.0, 100.0) if target
        when 'skillOne'
          target['skill'] = clamp(target['skill'] + v.to_i, 1, 5) if target
        when 'raise'
          target['sal'] = (target['sal'] * (1.0 + v.to_f)).round.to_f if target
        when 'salAll'
          c['team'].each { |m| m['sal'] = (m['sal'] * (1.0 + v.to_f)).round.to_f }
        when 'quit'
          if target
            c['team'].reject! { |m| m['id'] == target['id'] }
            notes << "#{target['n']} уходит из компании"
          end
        when 'cust'
          c['cohorts'].each { |co| co.each { |x| x['n'] = [0.0, x['n'] * (1.0 + v.to_f)].max } }
        when 'convP' then c['convP'] = clamp(c['convP'] + v.to_f, -0.3, 0.8)
        when 'churnP' then c['churnP'] = clamp(c['churnP'] + v.to_f, -0.5, 0.6)
        when 'fit' then c['fit'][v[0].to_i] = clamp(c['fit'][v[0].to_i] + v[1].to_f, -1.0, 1.5)
        when 'card'
          tpl = data['cardTpl'].find { |t| t['id'] == v }
          c['backlog'] << mk_card(g, c, tpl, 'Письмо сверху') if tpl
        when 'hire'
          nm = mk_member(g, v, 3)
          nm['newbie'] = 1
          if c['team'].length < cfg['maxTeam']
            c['team'] << nm
            notes << "В команду пришёл(ла) #{nm['n']}"
          end
        when 'stock' then c['stock'] = [0.0, c['stock'] * (1.0 + v.to_f)].max
        when 'units' then c['units'] = [0, c['units'] + v.to_i].max
        when 'priceMem' then c['priceMem'] = clamp(c['priceMem'] + v.to_f, 0.0, 1.0)
        when 'bugs' then c['bugs'] += v.to_f
        end
      end
      notes
    end

    def self.choose(g, c, item, idx)
      return nil if item.nil? || item['done']
      o = item['opts'][idx]
      return nil unless o
      item['done'] = true
      item['chosen'] = idx
      target = item['emp'] ? c['team'].find { |m| m['id'] == item['emp'] } : nil
      out = apply_fx(g, c, o['fx'], item['title'], target)
      if o['risk']
        r_obj = o['risk']
        if r_obj['r']
          c['pending'] << { 'due' => g['round'] + r_obj['r'], 'risk' => r_obj, 'src' => item['title'], 'emp' => item['emp'] }
        else
          if rand_f(g) < r_obj['p']
            apply_fx(g, c, r_obj['fx'], item['title'], target)
            out << (r_obj['msg'] || 'Риск сработал')
            item['riskHit'] = true
          else
            apply_fx(g, c, r_obj['okFx'], item['title'], target) if r_obj['okFx']
            out << r_obj['ok'] if r_obj['ok']
          end
        end
      end
      if o['code'] == 'loan30'
        take_loan(g, c, 30000, cfg['loanRate'], cfg['loanTerm'])
        c['period']['loanIn'] = (c['period']['loanIn'] || 0.0) + 30000.0
        out << 'Кредит 30 000 получен'
      elsif o['code'] == 'equity1'
        c['equity'] *= 0.99
      elsif o['code'] == 'equity5'
        c['equity'] *= 0.95
        c['period']['otherIn'] -= 20000.0
        c['period']['invIn'] = (c['period']['invIn'] || 0.0) + 20000.0
        c['rep']['raised'] += 20000.0
      end
      if o['later']
        lt = o['later']
        c['pending'] << { 'due' => g['round'] + (lt['r'] || 2), 'fx' => lt['fx'], 'msg' => lt['msg'], 'src' => item['title'], 'emp' => item['emp'] }
      end
      item['result'] = out.join('. ')
      if item['kind'] == 'case'
        c['rep']['cases'] << { 'r' => g['round'], 't' => item['title'], 'o' => o['t'], 'p' => item['principle'], 'fx' => o['fx'], 'later' => !!o['later'] }
      end
      c['rep']['decisions'] << { 'r' => g['round'], 'kind' => item['kind'], 't' => item['title'], 'o' => o['t'] }
      resolve_crisis_choice(g, c, o['code']) if item['kind'] == 'crisis'
      item['result']
    end

    def self.apply_pending(g, c)
      keep = []
      msgs = []
      c['pending'].each do |p|
        if p['due'] > g['round']
          keep << p
          next
        end
        target = p['emp'] ? c['team'].find { |m| m['id'] == p['emp'] } : nil
        if p['fx']
          apply_fx(g, c, p['fx'], p['src'], target)
          msgs << { 't' => p['src'], 'm' => p['msg'] || 'Отложенные последствия решения' }
        end
        if p['risk']
          r_obj = p['risk']
          if rand_f(g) < r_obj['p']
            apply_fx(g, c, r_obj['fx'], p['src'], target)
            msgs << { 't' => p['src'], 'm' => r_obj['msg'] || 'Риск сработал', 'bad' => true }
          else
            apply_fx(g, c, r_obj['okFx'], p['src'], target) if r_obj['okFx']
            msgs << { 't' => p['src'], 'm' => r_obj['ok'] } if r_obj['ok']
          end
        end
      end
      c['pending'] = keep
      msgs
    end

    # ---------- финансы ----------
    def self.take_loan(_g, c, amt, rate, term, silent = false)
      amt = amt.to_f
      pay = amt * rate / (1.0 - (1.0 + rate)**(-term))
      c['loans'] << { 'bal' => amt, 'rate' => rate, 'left' => term, 'pay' => pay, 'kind' => (rate >= cfg['urgentRate'] ? 'urgent' : 'loan') }
      c['cash'] += amt
      c['rep']['loans'] += 1 unless silent
    end

    def self.debt(c)
      sum(c['loans']) { |l| l['bal'] }
    end

    def self.avg_rev(c, n = 3)
      h = c['hist'].last(n)
      return 0.0 if h.empty?
      sum(h) { |x| x['rev'] } / h.length.to_f
    end

    def self.loan_limit(_g, c)
      [0, (((20000 + avg_rev(c) * 3 - debt(c)) / 1000.0).round * 1000)].max
    end

    def self.overdraft_limit(_g, c)
      cfg['overdraftBase'] + avg_rev(c) * 0.5
    end

    def self.stock_value(c)
      pipe_val = sum(c['pipe'].select { |p| p['kind'] == 'stock' }) { |p| p['units'] * p['uc'] }
      c['stock'] * c['stockCost'] + pipe_val
    end

    def self.customers(c, i = nil)
      if i.nil?
        sum(c['cohorts'].flatten) { |x| x['n'] }
      else
        sum(c['cohorts'][i] || []) { |x| x['n'] }
      end
    end

    def self.valuation(_g, c)
      return 0.0 if c['dead']
      h = c['hist']
      mrr = avg_rev(c, 3)
      growth = 0.0
      if h.length >= 4
        a = h[-4]['rev']
        b = h[-1]['rev']
        growth = a > 0 ? (b - a) / a / 3.0 : 0.0
      end
      last_op = h.empty? ? 0.0 : h[-1]['op']
      mult = 1.2 + clamp(growth, -0.2, 0.5) * 3.0 + (last_op > 0 ? 0.4 : 0.0)
      [0.0, mrr * 12.0 * mult].max + c['cash'] + c['recv'] + stock_value(c) - debt(c)
    end

    def self.seg_price(c, s)
      c['price'] * (1.0 - c['discount']) * (c['tiers'] ? s['tier'] : 1.0)
    end

    def self.seg_sens(g, s)
      {
        'p' => s['p'] * mod_mul(g, nil, 'pref_p'),
        'q' => s['q'] * mod_mul(g, nil, 'pref_q'),
        'u' => s['u'] * mod_mul(g, nil, 'pref_u'),
        'b' => s['b'] * mod_mul(g, nil, 'pref_b')
      }
    end

    def self.utility(g, c, s, ov = {})
      sn = seg_sens(g, s)
      price = ov.key?('price') ? ov['price'].to_f : seg_price(c, s)
      ref_p = s['ref'] * (1.0 - 0.15 * c['priceMem']) * (1.0 - 0.1 * g['market']['priceIdx'])
      q_val = ov.key?('q') ? ov['q'].to_f : c['q']
      u_val = ov.key?('u') ? ov['u'].to_f : c['u']
      b_val = ov.key?('brand') ? ov['brand'].to_f : c['brand']
      parts = {
        'price' => -sn['p'] * 1.9 * Math.log([0.05, price].max / ref_p),
        'q' => sn['q'] * (q_val - (25.0 + (g['market']['qAvg'] || 50.0) * 0.5)) / 18.0,
        'u' => sn['u'] * (u_val - (25.0 + (g['market']['uAvg'] || 50.0) * 0.5)) / 20.0,
        'brand' => sn['b'] * (b_val - (15.0 + (g['market']['bAvg'] || 30.0) * 0.5)) / 30.0,
        'fit' => c['fit'][s['i']] + (c['tiers'] && s['tier'] > 1 ? 0.15 : 0.0),
        'bugs' => -[1.0, c['bugs'] * 0.12].min
      }
      u_tot = parts.values.inject(0.0, :+)
      { 'U' => u_tot, 'A' => Math.exp(clamp(u_tot, -8.0, 8.0)), 'parts' => parts }
    end

    def self.ch_reach(g, c, ch, spend)
      return 0.0 if spend.nil? || spend <= 0
      adc = mod_mul(g, nil, 'adcost') * mod_mul(g, c, 'adcost')
      ch['max'] * (1.0 - Math.exp(-spend.to_f / ch['sat'])) / adc * (1.0 + c['reachP']) * mod_mul(g, c, 'reach')
    end

    def self.nps_of(g, c)
      avg_p = 0.0
      n = 0
      g['market']['segs'].each do |s|
        if c['segOpen'][s['i']]
          avg_p += seg_price(c, s) / s['ref']
          n += 1
        end
      end
      avg_p = n > 0 ? avg_p / n : 1.0
      clamp(((c['q'] - 50) * 0.9 + (c['u'] - 50) * 0.6 - c['bugs'] * 6 - (avg_p - 1) * 35 + 12 + (c['brand'] - 30) * 0.15).round, -100, 100)
    end

    # ---------- подготовка раунда ----------
    def self.prepare_round(g)
      st = stage_of(g)
      g['phase'] = 1
      g['market']['segs'].each { |s| s['open'] = true if s['i'] < 3 && st >= 2 }
      alive(g).each do |c|
        if st >= 2
          c['segOpen'][1] = true
          c['segOpen'][2] = true
        end
      end

      ev_now = g['market']['scheduled'].select { |e| e['r'] == g['round'] }
      g['market']['scheduled'] = g['market']['scheduled'].select { |e| e['r'] > g['round'] }
      g['market']['rumors'] = []
      g['thisEvents'] = []
      ev_now.each { |e| start_event(g, e['id']) unless e['fake'] }

      if g['round'] < g['N']
        ev_prob = g['scenario'] == 'crisis' ? 0.75 : 0.5
        if rand_f(g) < ev_prob
          ev = pick_event(g, false)
          if ev
            g['market']['scheduled'] << { 'r' => g['round'] + 1, 'id' => ev['id'] }
            g['market']['rumors'] << { 't' => ev['rumor'], 'real' => true } if rand_f(g) < 0.85
          end
        end
        if rand_f(g) < 0.2
          fe = pick_event(g, true)
          g['market']['rumors'] << { 't' => fe['rumor'], 'real' => false } if fe
        end
      end

      g['auctions'] = mk_auctions(g)
      alive(g).each do |c|
        c['dec'] = nil
        c['inbox'] = []
        c['caseItem'] = nil
        c['mini'] = nil
        c['bet'] = nil
        c['hyp'] = nil
        refill_backlog(g, c)
        c['pendMsgs'] = apply_pending(g, c)
        build_inbox(g, c)
        pick_case_or_mini(g, c)
        c['bet'] = mk_bet(g, c) if rand_f(g) < 0.4 && st >= 1
        c['dec'] = default_decision(g, c)
      end

      alive(g).each { |c| AI.decide(g, c) unless c['human'] }
    end

    def self.pick_event(g, fake = false)
      ind = g['ind']
      p_type = params(g)['t']
      pool = data['events'].select do |e|
        next false if e['ind'] && e['ind'] != ind
        next false if e['type'] && e['type'] != p_type
        next false if !fake && g['used']['events'].include?(e['id'])
        next false if e['stage'] && stage_of(g, g['round'] + 1) < e['stage']
        true
      end
      return nil if pool.empty?
      spec = pool.select { |e| e['ind'] }
      ev = (!spec.empty? && rand_f(g) < 0.55) ? pick(g, spec) : pick(g, pool)
      g['used']['events'] << ev['id'] unless fake
      ev
    end

    def self.start_event(g, id)
      ev = data['events'].find { |e| e['id'] == id }
      return unless ev
      dur = ev['dur'] || 2
      m = ev['mkt'] || {}
      add_mod(g, nil, 'adcost', m['adcost'], dur, ev['n']) if m['adcost']
      add_mod(g, nil, 'demand', m['demand'], dur, ev['n']) if m['demand']
      add_mod(g, nil, 'cogs', m['cogs'], dur, ev['n']) if m['cogs']
      %w[p q u b].each do |k|
        add_mod(g, nil, "pref_#{k}", m["pref_#{k}"], dur, ev['n']) if m["pref_#{k}"]
      end
      if m['seg']
        s = g['market']['segs'][m['seg'][0]]
        s['size'] = (s['size'] * m['seg'][1]).round if s
      end
      g['market']['priceIdx'] = clamp(g['market']['priceIdx'] + m['priceIdx'], 0.0, 1.0) if m['priceIdx']

      al = alive(g)
      targets = case ev['target']
                when 'all' then al
                when 'leader'
                  l = al.max_by { |c| customers(c) }
                  l ? [l] : []
                when 'random'
                  r_c = pick(g, al)
                  r_c ? [r_c] : []
                when 'two' then shuffle(g, al).first(2)
                else []
                end
      rec = {
        'id' => ev['id'], 'n' => ev['n'], 'd' => ev['d'], 'dur' => dur,
        'until' => g['round'] + dur - 1, 'targets' => targets.map { |c| c['id'] },
        'crisis' => !!ev['crisis']
      }
      g['market']['events'] << rec
      g['thisEvents'] << rec
      targets.each do |c|
        apply_fx(g, c, ev['fx'], ev['n']) if ev['fx']
        if ev['opts']
          cid = g['cid']
          g['cid'] += 1
          c['evItem'] = {
            'id' => "ev#{cid}", 'kind' => 'event', 'from' => 'Событие рынка',
            'title' => ev['n'], 'text' => ev['d'], 'opts' => clone_obj(ev['opts']),
            'req' => true, 'crisis' => !!ev['crisis']
          }
        end
      end
      suffix = (!targets.empty? && ev['target'] != 'all') ? " — затронуло: #{targets.map { |c| c['name'] }.join(', ')}" : ''
      g['feed'] << { 'r' => g['round'], 'kind' => 'event', 't' => "⚡ #{ev['n']}#{suffix}" }
    end

    def self.letter_allowed?(g, c, l)
      return false if c['usedL'].include?(l['id'])
      return false if (l['stage'] || 1) > stage_of(g)
      return false if l['type'] && l['type'] != params(g)['t']
      return false if l['needCustomers'] && customers(c) <= l['needCustomers']
      return false if l['needCashBelow'] && c['cash'] >= l['needCashBelow']
      true
    end

    def self.build_inbox(g, c)
      st = stage_of(g)
      c['inbox'] << crisis_item(g, c) if c['crisis'] != 0
      if c['evItem']
        c['inbox'] << c['evItem']
        c['evItem'] = nil
      end
      lp = data['letters'].select { |l| letter_allowed?(g, c, l) }
      if !lp.empty? && c['inbox'].length < 2
        l = pick(g, lp)
        c['usedL'] << l['id']
        id = g['cid']
        g['cid'] += 1
        c['inbox'] << {
          'id' => "l#{id}", 'kind' => 'letter', 'from' => l['from'],
          'title' => l['title'], 'text' => l['text'], 'opts' => clone_obj(l['opts']), 'req' => true
        }
      end
      if c['inbox'].length < 2 && rand_f(g) < 0.45
        sp = data['stories'].select do |s|
          !c['usedS'].include?(s['id']) &&
            (!s['role'] || c['team'].any? { |m| m['role'] == s['role'] }) &&
            (s['stage'] || 1) <= st
        end
        unless sp.empty?
          s_obj = pick(g, sp)
          c['usedS'] << s_obj['id']
          cands = c['team'].select { |m| !s_obj['role'] || m['role'] == s_obj['role'] }
          cands = cands.sort_by { |m| -m['skill'] } if s_obj['pickTop']
          emp = s_obj['pickTop'] ? cands[0] : pick(g, cands)
          if emp
            id = g['cid']
            g['cid'] += 1
            first_name = emp['n'].split(' ')[0]
            c['inbox'] << {
              'id' => "s#{id}", 'kind' => 'story', 'from' => "#{emp['n']} · #{data['roles'][emp['role']]['n']}",
              'title' => s_obj['title'], 'text' => s_obj['text'].gsub('{n}', first_name),
              'opts' => clone_obj(s_obj['opts']), 'req' => true, 'emp' => emp['id']
            }
          end
        end
      end
      (c['queued'] || []).each { |q| c['inbox'] << q }
      c['queued'] = []
      if c['inbox'].empty? && !data['letters'].empty?
        any_l = pick(g, data['letters'])
        id = g['cid']
        g['cid'] += 1
        c['inbox'] << {
          'id' => "l#{id}", 'kind' => 'letter', 'from' => any_l['from'],
          'title' => any_l['title'], 'text' => any_l['text'], 'opts' => clone_obj(any_l['opts']), 'req' => true
        }
      end
    end

    def self.pick_case_or_mini(g, c)
      st = stage_of(g)
      p_info = params(g)
      inv_r = invest_rounds(g)
      minis = []
      minis << 'crisis' if g['thisEvents'].any? { |e| e['crisis'] && e['targets'].include?(c['id']) }
      minis << 'pitch' if inv_r.include?(g['round'])
      ab_ready = c['research']['pending'].select { |p| p['type'] == 'ab' && p['ready'] <= g['round'] }
      minis << 'ab' unless ab_ready.empty?
      minis << 'prio' if g['round'] == 2 || (st >= 2 && rand_f(g) < 0.1)

      ind = ind_of(g)
      pool = data['cases'].select do |k|
        next false if c['usedC'].include?(k['id'])
        next false if k['ind'] && k['ind'] != ind['id']
        next false if k['type'] && k['type'] != p_info['t']
        next false if k['st'] && !k['st'].include?(st)
        true
      end
      if pool.empty?
        pool = data['cases'].select { |k| !c['usedC'].include?(k['id']) && (!k['ind'] || k['ind'] == ind['id']) && (!k['type'] || k['type'] == p_info['t']) }
      end
      spec = pool.select { |k| k['ind'] || k['type'] }
      k_item = (!spec.empty? && rand_f(g) < 0.45) ? pick(g, spec) : (!pool.empty? ? pick(g, pool) : nil)
      if k_item
        c['usedC'] << k_item['id']
        id = g['cid']
        g['cid'] += 1
        c['caseItem'] = {
          'id' => "k#{id}", 'kind' => 'case', 'from' => 'Ситуация раунда',
          'title' => k_item['title'], 'text' => k_item['text'],
          'opts' => clone_obj(k_item['opts']), 'principle' => k_item['p'], 'req' => true
        }
      end
      unless minis.empty?
        mtype = minis[0]
        c['mini'] = { 'type' => mtype, 'done' => false }
        c['mini']['investor'] = mk_investor(g, c) if mtype == 'pitch'
        c['mini']['card'] = ab_ready[0]['card'] if mtype == 'ab'
        c['mini']['tasks'] = mk_prio_tasks(g, c) if mtype == 'prio'
        c['mini']['steps'] = mk_crisis_steps(g, c) if mtype == 'crisis'
        c['caseItem'] = nil if g['preset']['cases'] != 'extended'
      end
    end

    # ---------- решения ----------
    def self.default_decision(g, c)
      last = c['lastDec']
      d = {
        'price' => c['price'], 'discount' => 0.0, 'tiers' => c['tiers'],
        'ch' => last ? clone_obj(last['ch']) : clone_obj(c['ch']),
        'units' => 0, 'buy' => 0, 'bids' => {}, 'loan' => 0, 'repay' => 0,
        'hire' => [], 'fire' => [], 'overtime' => false, 'bet' => false, 'enter' => false,
        'research' => [], 'plan' => [], 'confirmed' => { 'roadmap' => false, 'budget' => false }
      }
      st = stage_of(g)
      data['channels'].each { |ch| d['ch'][ch['id']] = 0 if ch['stage'] > st }
      d
    end

    def self.spend_of(g, c, d)
      p_info = params(g)
      s = {}
      s['ads'] = sum(data['channels']) { |ch| d['ch'][ch['id']] || 0 }
      s['research'] = sum(d['research'] || []) { |r| data['research'][r['type']]['cost'] }
      s['hire'] = (d['hire'] || []).length * cfg['hireFee']
      s['fire'] = sum(d['fire'] || []) do |id|
        m = c['team'].find { |x| x['id'] == id }
        m ? m['sal'] * cfg['severanceMonths'] : 0
      end
      s['units'] = 0.0
      if p_info['t'] == 'inv'
        s['units'] = (d['buy'] || 0) * p_info['unitCost'] * (1.0 - c['cogsP']) * mod_mul(g, nil, 'cogs') * mod_mul(g, c, 'cogs')
      elsif (d['units'] || 0) > 0
        s['units'] = d['units'] * p_info['unit']['fee']
      end
      s['bids'] = sum((d['bids'] || {}).values)
      s['enter'] = d['enter'] ? cfg['entryCost'] : 0
      s['bet'] = (d['bet'] && c['bet']) ? c['bet']['cost'] : 0
      s['total'] = s['ads'] + s['research'] + s['hire'] + s['fire'] + s['units'] + s['bids'] + s['enter'] + s['bet']
      s
    end

    def self.budget_check(g, c, d)
      s = spend_of(g, c, d)
      errs = []
      warn = []
      avail = c['cash'] + (d['loan'] || 0) + overdraft_limit(g, c)
      errs << "Банк одобрит не больше #{fmt(loan_limit(g, c))}" if (d['loan'] || 0) > loan_limit(g, c)
      if s['total'] > 0 && s['total'] > [0.0, avail].max
        errs << "Не хватает денег: расходы #{fmt(s['total'])}, доступно с овердрафтом #{fmt([0.0, avail].max)}"
      end
      free_cash = [0.0, c['cash'] + (d['loan'] || 0) - (s['total'] - s['bids'])].max
      errs << 'Ставки на аукционах можно делать только из свободных денег (без овердрафта)' if s['bids'] > free_cash
      if c['board'] > 0
        cap_ads = [3000.0, avg_rev(c) * 0.4].max
        errs << "Совет директоров ограничил рекламу: максимум #{fmt(cap_ads)}" if s['ads'] > cap_ads
      end
      errs << 'Цена должна быть больше нуля' if d['price'].to_f <= 0
      team_after = c['team'].length + (d['hire'] || []).length - (d['fire'] || []).length
      errs << "В команде не больше #{cfg['maxTeam']} человек" if team_after > cfg['maxTeam']
      errs << "В команде должно остаться минимум #{cfg['minTeam']} человека" if team_after < cfg['minTeam']
      warn << "Часть трат уйдёт в овердрафт под #{pct(cfg['overdraftRate'])} в месяц" if s['total'] > c['cash'] + (d['loan'] || 0)
      errs << 'Вы уже вышли на новый рынок' if d['enter'] && c['segOpen'][3]
      { 'ok' => errs.empty?, 'errs' => errs, 'warn' => warn, 'spend' => s }
    end

    # ---------- аукционы ----------
    def self.mk_auctions(g)
      st = stage_of(g)
      sp = sprint(g)
      m = (0.6 + st * 0.4) * sp
      partner = pick(g, data['partners'])
      tender_val = (9000 * m).round
      slots = [
        { 'id' => 'ad', 'n' => 'Реклама на главном портале', 'd' => 'Огромный баннер на месяц: сразу много новых охватов во всех открытых сегментах', 'min' => (1500 * m / 100.0).round * 100, 'val' => (14000 * m).round, 'bids' => {} },
        { 'id' => 'partner', 'n' => 'Партнёрский контракт', 'd' => "Совместная акция (#{partner}): конверсия +12% на 3 мес. и +3 бренда", 'min' => (2000 * m / 100.0).round * 100, 'partner' => partner, 'bids' => {} },
        { 'id' => 'tender', 'n' => 'Крупный корпоративный заказ', 'd' => "Выручка #{fmt(tender_val)} в следующем месяце и +2 бренда, но команда занята (−15% сил)", 'min' => (3000 * m / 100.0).round * 100, 'val' => tender_val, 'bids' => {} }
      ]
      g['lots'].each do |l|
        if l['kind'] == 'clients'
          slots << { 'id' => "lot_c_#{l['from']}", 'n' => "Клиенты банкрота «#{l['name']}»", 'd' => "Около #{fmt(l['n'])} клиентов перейдут победителю", 'min' => (l['n'] * 3 / 100.0).round * 100, 'lot' => l, 'bids' => {} }
        elsif l['kind'] == 'team'
          names = l['members'].map { |mb| "#{mb['n']} (#{data['roles'][mb['role']]['n']})" }.join(', ')
          slots << { 'id' => "lot_t_#{l['from']}", 'n' => "Команда банкрота «#{l['name']}»", 'd' => "Опытные сотрудники: #{names}", 'min' => 2000, 'lot' => l, 'bids' => {} }
        end
      end
      g['lots'] = []
      slots
    end

    def self.resolve_auctions(g)
      res = []
      g['auctions'].each do |sl|
        bids = []
        alive(g).each do |c|
          b = c['dec'] && c['dec']['bids'] ? (c['dec']['bids'][sl['id']] || 0).to_f : 0.0
          bids << { 'c' => c, 'b' => b, 'tie' => rand_f(g) } if b >= sl['min']
        end
        if bids.empty?
          res << { 'slot' => sl, 'win' => nil, 'bids' => [] }
          next
        end
        bids.sort_by! { |x| [-x['b'], -x['tie']] }
        w = bids[0]
        bids.each_with_index do |x, i|
          pay = i == 0 ? x['b'] : x['b'] * (1.0 - cfg['auctionRefund'])
          x['c']['cash'] -= pay
          x['c']['period']['bids'] = (x['c']['period']['bids'] || 0.0) + pay
        end
        c = w['c']
        c['slotReach'] = sl['val'] || 12000 if sl['id'] == 'ad'
        if sl['id'] == 'partner'
          add_mod(g, c, 'conv', 1.12, 3, 'Партнёрский контракт')
          c['brand'] = clamp(c['brand'] + 3, 0.0, 100.0)
        end
        if sl['id'] == 'tender'
          c['tender'] = sl['val']
          add_mod(g, c, 'cap', 0.85, 2, 'Тендер')
          c['brand'] = clamp(c['brand'] + 2, 0.0, 100.0)
        end
        if sl['lot'] && sl['lot']['kind'] == 'clients'
          seg = c['segOpen'].index(true) || 0
          n = (sl['lot']['n'] * 0.6).round
          sl['lot']['segs'].each_with_index do |sn, i|
            tgt = c['segOpen'][i] ? i : seg
            c['cohorts'][tgt] << { 'r' => g['round'], 'n' => (sn * 0.6).round.to_f }
          end
          sl['got'] = n
        end
        if sl['lot'] && sl['lot']['kind'] == 'team'
          sl['lot']['members'].each do |mb|
            if c['team'].length < cfg['maxTeam']
              id = g['cid']
              g['cid'] += 1
              mb['id'] = "e#{id}"
              mb['morale'] = 60.0
              c['team'] << mb
            end
          end
        end
        res << { 'slot' => sl, 'win' => c['id'], 'price' => w['b'], 'bids' => bids.map { |x| { 'id' => x['c']['id'], 'b' => x['b'] } } }
        g['feed'] << { 'r' => g['round'], 'kind' => 'auction', 'co' => c['id'], 't' => "#{c['name']} выиграла «#{sl['n']}» за #{fmt(w['b'])}#{bids.length > 1 ? " (ставок: #{bids.length})" : ''}" }
      end
      res
    end

    def self.mk_bet(g, _c)
      st = stage_of(g)
      b = pick(g, data['bets'])
      m = 0.6 + st * 0.4
      {
        'id' => b['id'], 'n' => b['n'], 'd' => b['d'],
        'cost' => (b['cost'] * m / 100.0).round * 100,
        'p' => b['p'], 'win' => clone_obj(b['win']), 'lose' => clone_obj(b['lose']),
        'wt' => b['wt'], 'lt' => b['lt']
      }
    end

    # ---------- инвестиции и мини-игры ----------
    def self.mk_investor(g, _c)
      clone_obj(pick(g, data['investors']))
    end

    def self.pitch_metrics(_g, c)
      h = c['hist']
      l = h[-1] || {}
      f = h[[0, h.length - 4].max] || l
      growth_str = (f['rev'] && f['rev'] > 0) ? pct((l['rev'] - f['rev']) / f['rev']) : '—'
      ltv_cac = (l['cac'] && l['cac'] > 0) ? format('%.1f', l['ltv'] / l['cac']).tr('.', ',') : '—'
      [
        { 'id' => 'newCust', 'n' => 'Новые клиенты за месяц', 'v' => fmt(l['new'] || 0), 'good' => (l['new'] || 0) > 150 },
        { 'id' => 'growth', 'n' => 'Рост выручки за 3 месяца', 'v' => growth_str, 'good' => (f['rev'] && f['rev'] > 0) && (l['rev'] - f['rev']) / f['rev'] > 0.25 },
        { 'id' => 'share', 'n' => 'Доля рынка', 'v' => pct(l['share'] || 0), 'good' => (l['share'] || 0) > 0.18 },
        { 'id' => 'margin', 'n' => 'Валовая маржа', 'v' => pct(l['gm'] || 0), 'good' => (l['gm'] || 0) > 0.5 },
        { 'id' => 'op', 'n' => 'Прибыль компании', 'v' => fmt(l['op'] || 0), 'good' => (l['op'] || 0) > 0 },
        { 'id' => 'cash', 'n' => 'Денег на счёте', 'v' => fmt(c['cash']), 'good' => c['cash'] > 50000 },
        { 'id' => 'retention', 'n' => 'Удержание клиентов', 'v' => pct(1.0 - (l['churnRate'] || 0)), 'good' => (l['churnRate'] || 1) < 0.06 },
        { 'id' => 'nps', 'n' => 'Лояльность (NPS)', 'v' => (l['nps'] || 0).to_s, 'good' => (l['nps'] || 0) > 25 },
        { 'id' => 'ltv', 'n' => 'LTV / CAC', 'v' => ltv_cac, 'good' => (l['cac'] && l['cac'] > 0) && l['ltv'] / l['cac'] > 3 }
      ]
    end

    def self.pitch_score(g, c, inv, picks, arg)
      ms = pitch_metrics(g, c)
      s = 0.0
      (picks || []).each do |id|
        m = ms.find { |x| x['id'] == id }
        next unless m
        liked = inv['likes'].include?(id)
        s += liked ? (m['good'] ? 0.25 : 0.1) : (m['good'] ? 0.05 : -0.03)
      end
      s += 0.25 if arg == inv['prof']
      clamp(s, 0.0, 1.0)
    end

    def self.pitch_offer(g, c, inv, score)
      pre = [80000.0, valuation(g, c)].max * (0.75 + 0.5 * score) * (0.85 + c['mgmt'] / 400.0)
      amount = (clamp(pre * 0.2, 20000.0, 150000.0) * (0.5 + score) / 1000.0).round * 1000
      return { 'amount' => 0, 'share' => 0, 'pre' => pre, 'text' => 'Инвестор вежливо отказался: цифры не убедили.' } if score < 0.15
      share = amount / (pre + amount)
      q = [2, (g['N'] / 4.0).round].max
      l = c['hist'][-1] || {}
      kpi = case inv['kpi']
            when 'growth' then { 'type' => 'cust', 'target' => (customers(c) * 1.4).round, 'd' => "Клиентов не меньше #{fmt(customers(c) * 1.4)}" }
            when 'profit' then { 'type' => 'op', 'target' => 0, 'd' => 'Выйти в прибыль (> 0)' }
            else
              t = [0.04, (l['churnRate'] || 0.08) * 0.85].max
              { 'type' => 'churn', 'target' => t, 'd' => "Отток не выше #{pct(t, 1)}" }
            end
      { 'amount' => amount, 'share' => share, 'pre' => pre, 'kpi' => kpi, 'due' => [g['N'], g['round'] + q].min, 'text' => '' }
    end

    def self.accept_investment(g, c, offer, inv_name)
      c['cash'] += offer['amount']
      c['period']['invIn'] = (c['period']['invIn'] || 0.0) + offer['amount']
      c['equity'] *= (1.0 - offer['share'])
      c['inv'] << { 'n' => inv_name, 'amount' => offer['amount'], 'share' => offer['share'], 'kpi' => offer['kpi'], 'due' => offer['due'], 'r' => g['round'] }
      c['rep']['raised'] += offer['amount']
      g['feed'] << { 'r' => g['round'], 'kind' => 'invest', 'co' => c['id'], 't' => "#{c['name']} привлекла #{fmt(offer['amount'])} инвестиций!" }
    end

    def self.check_kpi(g, c)
      c['inv'].each do |iv|
        next if iv['checked'] || iv['due'] > g['round']
        iv['checked'] = true
        l = c['hist'][-1] || {}
        ok = case iv['kpi']['type']
             when 'cust' then customers(c) >= iv['kpi']['target']
             when 'op' then (l['op'] || 0) > 0
             else (l['churnRate'] || 1.0) <= iv['kpi']['target']
             end
        iv['met'] = ok
        if !ok
          c['board'] = 4
          c['mgmt'] = clamp(c['mgmt'] - 8, 0.0, 100.0)
          id = g['cid']
          g['cid'] += 1
          c['queued'] << {
            'id' => "b#{id}", 'kind' => 'letter', 'from' => 'Инвестор / Совет директоров',
            'title' => 'Обещание (KPI) не выполнено',
            'text' => "Мы договаривались: «#{iv['kpi']['d']}». Цель не достигнута. Следующие 4 месяца бюджет на рекламу ограничен 40% от выручки.",
            'req' => true,
            'opts' => [
              { 't' => 'Принять ограничения и показать план', 'fx' => { 'mgmt' => 2 } },
              { 't' => 'Спорить с советом', 'fx' => { 'mgmt' => -4, 'morale' => -3 }, 'risk' => { 'p' => 0.5, 'fx' => { 'mgmt' => -4 }, 'msg' => 'Совет ещё сильнее давит: −4 к управлению' } }
            ]
          }
        else
          c['mgmt'] = clamp(c['mgmt'] + 4, 0.0, 100.0)
        end
      end
    end

    def self.mk_prio_tasks(g, _c)
      names = ['Срочный фикс для важного клиента', 'Удобный экран настроек', 'Экспорт отчёта', 'Ускорить оплату', 'Тёмная тема', 'Умные уведомления', 'График для инвестора', 'Быстрая регистрация']
      shuffle(g, names).first(6).map { |n| { 'n' => n, 'v' => ri(g, 2, 9), 'c' => ri(g, 2, 7) } }
    end

    def self.prio_best(tasks, cap)
      best = 0
      (0...(1 << tasks.length)).each do |mask|
        v = 0
        w = 0
        tasks.each_with_index do |t, i|
          if (mask & (1 << i)) != 0
            v += t['v']
            w += t['c']
          end
        end
        best = v if w <= cap && v > best
      end
      best
    end

    def self.mk_crisis_steps(g, _c)
      shuffle(g, data['crisisSteps']).first(3)
    end

    def self.mini_result(g, c, res)
      m = c['mini']
      return nil if m.nil? || m['done']
      m['done'] = true
      out = ''
      if res['skip']
        c['mgmt'] = clamp(c['mgmt'] - 3, 0.0, 100.0)
        c['rep']['skips'] += 1
        out = 'Мини-игра пропущена: выбрано стандартное решение, −3 к качеству управления.'
        out += ' Инвестор не получил выступления.' if m['type'] == 'pitch'
        if m['type'] == 'ab'
          card = find_card(c, m['card'])
          narrow_card(card, 0.4) if card
          c['research']['pending'].reject! { |p| p['type'] == 'ab' && p['card'] == m['card'] }
        end
        if m['type'] == 'crisis'
          apply_fx(g, c, { 'brand' => -4, 'churn' => [1.15, 2] }, 'Кризисный штаб')
          out += ' Реакция запоздала: −4 бренда.'
        end
        m['result'] = out
        return out
      end

      case m['type']
      when 'pitch'
        sc = pitch_score(g, c, m['investor'], res['picks'] || [], res['arg'])
        m['score'] = sc
        m['offer'] = pitch_offer(g, c, m['investor'], sc)
        out = m['offer']['amount'] > 0 ?
          "Предложение: #{fmt(m['offer']['amount'])} за #{pct(m['offer']['share'], 1)} компании. Условие: #{m['offer']['kpi']['d']} к месяцу #{m['offer']['due']}." :
          m['offer']['text']
        m['result'] = out
        m['awaitAccept'] = m['offer']['amount'] > 0
        m['done'] = !m['awaitAccept']
      when 'interview'
        sc2 = clamp(res['score'].to_f, 0.0, 1.0)
        seg_idx = (res['seg'] || m['seg'] || 0).to_i
        s = g['market']['segs'][seg_idx] || g['market']['segs'][0]
        tpl = data['cardTpl'].find { |t| t['m'] == 'fit' && t['seg'] == s['i'] }
        c['backlog'] << mk_card(g, c, tpl, 'Интервью', { 'conf' => (45 + sc2 * 50).round }) if tpl
        sn = seg_sens(g, s)
        top = [['цена', sn['p']], ['качество', sn['q']], ['удобство', sn['u']], ['бренд и доверие', sn['b']]].sort_by { |x| -x[1] }
        out = if sc2 >= 0.6
                "Вы услышали реальную боль: для «#{s['n']}» важнее всего #{top[0][0]}, затем #{top[1][0]}. Добавлена карточка с высокой точностью!"
              else
                'Наводящие вопросы смазали ответы — карточка добавлена, но точность невысокая.'
              end
        c['knownNeeds'] ||= {}
        c['knownNeeds'][s['i'].to_s] = { 'top' => top.map { |x| x[0] }, 'r' => g['round'] } if sc2 >= 0.6
        m['result'] = out
      when 'ab'
        card2 = find_card(c, m['card'])
        acc = clamp(res['acc'].to_f, 0.0, 1.0)
        narrow_card(card2, 0.15 + (1.0 - acc) * 0.5) if card2
        c['research']['pending'].reject! { |p| p['type'] == 'ab' && p['card'] == m['card'] }
        out = card2 ? "Прогноз для «#{card2['t']}» уточнён: #{range_text(card2)}, уверенность #{card2['conf']}%." : 'Карточка уже недоступна.'
        m['result'] = out
      when 'prio'
        sc3 = clamp(res['score'].to_f, 0.0, 1.0)
        c['mgmt'] = clamp(c['mgmt'] + (sc3 * 5 - 1).round, 0.0, 100.0)
        add_mod(g, c, 'cap', 1.0 + 0.08 * sc3, 1, 'Приоритизация')
        out = "Вы собрали #{(sc3 * 100).round}% от максимальной пользы. Силы команды на следующий месяц +#{(8 * sc3).round}%!"
        m['result'] = out
      when 'crisis'
        outs = []
        (res['choices'] || []).each_with_index do |ci, i|
          st = m['steps'][i]
          next unless st
          o = st['opts'][ci.nil? ? st['def'] : ci.to_i]
          apply_fx(g, c, o['fx'], 'Кризисный штаб')
          outs << o['r']
          c['mgmt'] = clamp(c['mgmt'] - 2, 0.0, 100.0) if ci.nil?
        end
        out = outs.join(' ')
        m['result'] = out
      end
      out
    end

    def self.accept_pitch(g, c, yes)
      m = c['mini']
      return unless m && m['type'] == 'pitch' && m['awaitAccept']
      m['awaitAccept'] = false
      m['done'] = true
      if yes
        accept_investment(g, c, m['offer'], m['investor']['n'])
        m['result'] += ' Сделка закрыта!'
      else
        m['result'] += ' Вы отказались — 100% решений остаётся у вас.'
      end
    end

    def self.find_card(c, id)
      k = c['backlog'].find { |x| x['id'] == id }
      return k if k
      a = c['active'].find { |x| x['card']['id'] == id }
      a ? a['card'] : nil
    end

    def self.narrow_card(card, w)
      span = (card['hi'] - card['lo']).abs
      span = card['real'].abs if span == 0
      span = 1.0 if span == 0
      half = span * w / 2.0
      card['lo'] = card['real'] - half
      card['hi'] = card['real'] + half
      card['conf'] = clamp((95 - w * 60).round, 55, 95)
      card['tested'] = true
    end

    def self.range_text(card)
      f = lambda do |v|
        if %w[conv churn arpu cogs capx reach].include?(card['m'])
          (v >= 0 ? '+' : '') + format('%.0f', v * 100) + '%'
        elsif card['m'] == 'fit'
          (v >= 0 ? '+' : '') + format('%.2f', v).tr('.', ',')
        elsif card['m'] == 'td'
          '−' + v.round.to_s
        else
          (v >= 0 ? '+' : '') + v.round.to_s
        end
      end
      "#{f.call(card['lo'])}…#{f.call(card['hi'])}"
    end

    # ---------- кризис и банкротство ----------
    def self.crisis_item(g, c)
      gap = [0.0, -c['cash'] - overdraft_limit(g, c) * 0.5].max
      big = []
      cnt = Hash.new(0)
      c['team'].each { |m| cnt[m['role']] += 1 }
      c['team'].sort_by { |m| -m['sal'] }.each do |m|
        if big.length < 2 && cnt[m['role']] > 1
          big << m
          cnt[m['role']] -= 1
        end
      end
      if big.length < 2
        c['team'].sort_by { |m| -m['sal'] }.each do |m|
          big << m if big.length < 2 && !big.include?(m) && m['role'] != 'dev'
        end
      end
      saved = sum(big) { |m| m['sal'] }
      cust = customers(c)
      sell_n = (cust * 0.3).round
      arpu = (!c['hist'].empty? ? c['hist'][-1]['arpu'] : c['price']) || c['price']
      sell_cash = (sell_n * arpu * 2.5 / 100.0).round * 100
      urg = ([20000.0, gap + 20000.0].max / 1000.0).round * 1000
      inv_a = ([40000.0, gap + 40000.0].max / 1000.0).round * 1000
      id = g['cid']
      g['cid'] += 1
      {
        'id' => "cr#{id}", 'kind' => 'crisis', 'from' => 'Финансовый директор',
        'title' => 'Срочно: в компании кончились деньги!', 'req' => true, 'crisis' => true,
        'text' => "На счёте #{fmt(c['cash'])}, лимит минуса (овердрафта) — #{fmt(overdraft_limit(g, c))}. Если не выправиться в этом месяце, компания обанкротится. Выберите спасательный шаг:",
        'opts' => [
          { 't' => 'Сократить двух самых дорогих сотрудников', 'd' => "Экономия #{fmt(saved)} в мес., настроение −12", 'code' => 'cut' },
          { 't' => 'Продать 30% клиентов конкуренту', 'd' => "Сразу +#{fmt(sell_cash)}, минус #{fmt(sell_n)} клиентов и −5 бренда", 'code' => 'sell' },
          { 't' => "Взять срочный займ #{fmt(urg)}", 'd' => "Под #{pct(cfg['urgentRate'])} в мес. на #{cfg['urgentTerm']} мес.", 'code' => 'urgent' },
          { 't' => 'Жёсткий инвестор', 'd' => "+#{fmt(inv_a)} за 40% компании и лимит на рекламу", 'code' => 'harsh' }
        ],
        'calc' => { 'saved' => saved, 'big' => big.map { |m| m['id'] }, 'sellN' => sell_n, 'sellCash' => sell_cash, 'urg' => urg, 'invA' => inv_a }
      }
    end

    def self.resolve_crisis_choice(g, c, code)
      it = c['inbox'].find { |x| x['kind'] == 'crisis' }
      return unless it
      k = it['calc']
      case code
      when 'cut'
        c['team'].reject! { |m| k['big'].include?(m['id']) }
        apply_fx(g, c, { 'morale' => -12 }, 'Кризис')
        c['pending'] << { 'due' => g['round'] + 2, 'fx' => { 'cash' => -k['saved'] }, 'msg' => 'Выплачено отложенное выходное пособие', 'src' => 'Сокращение' }
        c['rep']['fires'] += 2
      when 'sell'
        c['cohorts'].each { |co| co.each { |x| x['n'] *= 0.7 } }
        c['cash'] += k['sellCash']
        c['period']['otherIn'] += k['sellCash']
        c['period']['list'] << { 's' => 'Продажа части клиентов', 'v' => k['sellCash'] }
        c['brand'] = clamp(c['brand'] - 5, 0.0, 100.0)
      when 'urgent'
        take_loan(g, c, k['urg'], cfg['urgentRate'], cfg['urgentTerm'])
        c['period']['loanIn'] = (c['period']['loanIn'] || 0.0) + k['urg']
      when 'harsh'
        c['cash'] += k['invA']
        c['period']['invIn'] = (c['period']['invIn'] || 0.0) + k['invA']
        c['equity'] *= 0.6
        c['board'] = 6
        c['inv'] << { 'n' => 'Антикризисный фонд', 'amount' => k['invA'], 'share' => 0.4, 'kpi' => { 'type' => 'op', 'target' => 0, 'd' => 'Выйти в прибыль' }, 'due' => [g['N'], g['round'] + 6].min, 'r' => g['round'] }
        c['rep']['raised'] += k['invA']
      end
    end

    def self.go_bankrupt(g, c, cause)
      c['dead'] = true
      c['deadRound'] = g['round']
      c['deathCause'] = cause
      segs = c['cohorts'].map { |co| sum(co) { |x| x['n'] } }
      n = sum(segs)
      g['lots'] << { 'kind' => 'clients', 'from' => c['id'], 'name' => c['name'], 'n' => n.round, 'segs' => segs } if n > 30
      top = c['team'].sort_by { |a| -a['skill'] }.first(2).map do |m|
        x = clone_obj(m)
        x['newbie'] = 1
        x
      end
      g['lots'] << { 'kind' => 'team', 'from' => c['id'], 'name' => c['name'], 'members' => top } unless top.empty?
      c['cohorts'] = [[], [], [], []]
      g['feed'] << { 'r' => g['round'], 'kind' => 'bankrupt', 'co' => c['id'], 't' => "💥 #{c['name']} обанкротилась! Клиенты и сотрудники выставлены на торги." }
    end

    # ---------- РАСЧЁТ РАУНДА ----------
    def self.resolve_round(g)
      return g['results'] if g['resolved'] >= g['round'] || g['finished']
      g['resolved'] = g['round']
      p_info = params(g)
      st = stage_of(g)
      mon = month_of(g)
      season = ind_of(g)['season'][mon]
      sp = sprint(g)
      comps = alive(g)
      res = { 'round' => g['round'], 'month' => mon, 'per' => {}, 'auctions' => [], 'bets' => [], 'events' => g['thisEvents'].dup, 'lines' => [] }
      start_state = {}

      comps.each do |c|
        start_state[c['id']] = {
          'cash' => c['cash'], 'cust' => customers(c), 'q' => c['q'],
          'u' => c['u'], 'brand' => c['brand'], 'td' => c['td'],
          'rank' => rank_of(g, c), 'val' => valuation(g, c)
        }
        c['flow'] = {
          'rev' => 0.0, 'collected' => 0.0, 'cogs' => 0.0, 'ret' => 0.0, 'sal' => 0.0, 'rent' => 0.0,
          'infra' => 0.0, 'mkt' => 0.0, 'research' => 0.0,
          'other' => (c['period']['other'] || 0.0), 'otherIn' => (c['period']['otherIn'] || 0.0),
          'interest' => 0.0, 'principal' => 0.0,
          'loanIn' => (c['period']['loanIn'] || 0.0), 'invIn' => (c['period']['invIn'] || 0.0),
          'bids' => (c['period']['bids'] || 0.0), 'stockBuy' => 0.0, 'hire' => 0.0, 'sever' => 0.0,
          'unitFee' => 0.0, 'entry' => 0.0, 'bet' => 0.0, 'writeoff' => 0.0, 'license' => 0.0, 'tender' => 0.0
        }
        c['slotReach'] = 0.0
      end

      # 1. решения компаний
      comps.each do |c|
        d = c['dec'] || default_decision(g, c)
        c['lastDec'] = clone_obj(d)
        f = c['flow']

        old_p = c['price']
        c['prevPrice'] = old_p
        c['price'] = [0.5, (d['price'] || old_p).to_f].max
        c['discount'] = clamp((d['discount'] || 0.0).to_f, 0.0, 0.5)
        c['tiers'] = !!d['tiers'] && st >= 3
        if c['price'] < old_p * 0.93
          c['priceMem'] = clamp(c['priceMem'] + (old_p - c['price']) / old_p, 0.0, 1.0)
          g['feed'] << { 'r' => g['round'], 'kind' => 'price', 'co' => c['id'], 't' => "#{c['name']} снизила цену на #{pct((old_p - c['price']) / old_p)}" }
        end
        if c['price'] > old_p * 1.07
          g['feed'] << { 'r' => g['round'], 'kind' => 'price', 'co' => c['id'], 't' => "#{c['name']} подняла цену на #{pct((c['price'] - old_p) / old_p)}" }
        end
        if c['discount'] > 0
          c['priceMem'] = clamp(c['priceMem'] + c['discount'] * 0.6, 0.0, 1.0)
          g['market']['priceIdx'] = clamp(g['market']['priceIdx'] + 0.05, 0.0, 1.0) if c['discount'] >= 0.15
        end

        c['ch'] = {}
        data['channels'].each do |ch|
          c['ch'][ch['id']] = ch['stage'] <= st ? [0, ((d['ch'] || {})[ch['id']] || 0).to_f.round].max : 0
        end
        f['mkt'] = sum(data['channels']) { |ch| c['ch'][ch['id']] }
        c['cash'] -= f['mkt']

        (d['fire'] || []).each do |id|
          m = c['team'].find { |x| x['id'] == id }
          next if m.nil? || c['team'].length <= cfg['minTeam']
          sev = m['sal'] * cfg['severanceMonths']
          c['cash'] -= sev
          f['sever'] += sev
          c['team'].reject! { |x| x['id'] == id }
          c['team'].each { |x| x['morale'] = clamp(x['morale'] - (x['trait'] == 'calm' ? 3 : 6), 5.0, 100.0) }
          c['rep']['fires'] += 1
          g['feed'] << { 'r' => g['round'], 'kind' => 'team', 'co' => c['id'], 't' => "#{c['name']} сократила сотрудника (#{data['roles'][m['role']]['n'].downcase})" }
        end
        (d['hire'] || []).each do |role|
          break if c['team'].length >= cfg['maxTeam']
          m = mk_member(g, role)
          m['newbie'] = 2
          c['team'] << m
          c['cash'] -= cfg['hireFee']
          f['hire'] += cfg['hireFee']
          g['feed'] << { 'r' => g['round'], 'kind' => 'team', 'co' => c['id'], 't' => "#{c['name']} наняла: #{data['roles'][role]['n'].downcase}" } unless c['human']
        end

        if (d['loan'] || 0) > 0
          amt = [d['loan'].to_f, loan_limit(g, c)].min
          if amt > 0
            take_loan(g, c, amt, cfg['loanRate'], cfg['loanTerm'])
            f['loanIn'] += amt
          end
        end
        if (d['repay'] || 0) > 0
          rp = [d['repay'].to_f, debt(c), [0.0, c['cash']].max].min
          left = rp
          c['loans'].each do |l|
            x = [l['bal'], left].min
            l['bal'] -= x
            left -= x
          end
          c['loans'].select! { |l| l['bal'] > 1 }
          c['cash'] -= rp
          f['principal'] += rp
        end

        if p_info['t'] == 'inv'
          if (d['buy'] || 0) > 0
            uc = p_info['unitCost'] * (1.0 - c['cogsP']) * mod_mul(g, nil, 'cogs') * mod_mul(g, c, 'cogs')
            cost = d['buy'].to_f * uc
            c['cash'] -= cost
            f['stockBuy'] += cost
            c['pipe'] << { 'kind' => 'stock', 'units' => d['buy'].to_f, 'uc' => uc, 'arrive' => g['round'] + (p_info['lead'] || 0) }
          end
        else
          u_delta = (d['units'] || 0).to_i
          if u_delta > 0
            fee = u_delta * p_info['unit']['fee']
            c['cash'] -= fee
            f['unitFee'] += fee
            if p_info['unit']['lead'] > 0
              c['pipe'] << { 'kind' => 'units', 'units' => u_delta, 'arrive' => g['round'] + p_info['unit']['lead'] }
            else
              c['units'] += u_delta
            end
          elsif u_delta < 0
            c['units'] = [1, c['units'] + u_delta].max
          end
        end

        c['pipe'] = c['pipe'].select do |p|
          if p['arrive'] > g['round']
            true
          else
            if p['kind'] == 'stock'
              tot = c['stock'] + p['units']
              c['stockCost'] = tot > 0 ? (c['stock'] * c['stockCost'] + p['units'] * p['uc']) / tot : p['uc']
              c['stock'] = tot
            elsif p['kind'] == 'units'
              c['units'] += p['units']
            end
            false
          end
        end

        (d['research'] || []).each do |rs|
          r0 = data['research'][rs['type']]
          next unless r0
          c['cash'] -= r0['cost']
          f['research'] += r0['cost']
          next if rs['type'] == 'interview'
          c['research']['pending'] << { 'type' => rs['type'], 'ready' => g['round'] + r0['wait'], 'card' => rs['card'], 'ordered' => g['round'] }
          if rs['type'] == 'ab'
            k = find_card(c, rs['card'])
            k['abPending'] = true if k
          end
        end

        if d['enter'] && !c['segOpen'][3] && st >= 3
          c['cash'] -= cfg['entryCost']
          f['entry'] += cfg['entryCost']
          c['segOpen'][3] = true
          g['market']['segs'][3]['open'] = true
          g['feed'] << { 'r' => g['round'], 'kind' => 'expand', 'co' => c['id'], 't' => "#{c['name']} вышла на новый рынок: «#{g['market']['segs'][3]['n']}»" }
        end

        if d['bet'] && c['bet']
          c['cash'] -= c['bet']['cost']
          f['bet'] += c['bet']['cost']
          win = rand_f(g) < c['bet']['p']
          apply_fx(g, c, win ? c['bet']['win'] : c['bet']['lose'], c['bet']['n'])
          res['bets'] << { 'co' => c['id'], 'n' => c['bet']['n'], 'win' => win, 't' => win ? c['bet']['wt'] : c['bet']['lt'] }
          c['rep']['bets'] << { 'r' => g['round'], 'n' => c['bet']['n'], 'win' => win, 'cost' => c['bet']['cost'] }
        end
        c['overtime'] = !!d['overtime']
      end

      # 2. аукционы
      res['auctions'] = resolve_auctions(g)

      # 3. работа команды и релизы
      comps.each do |c|
        d = c['lastDec']
        rel = []
        paused_ids = allocate(g, c, d)['paused']
        (d['plan'] || []).each do |p|
          card = c['backlog'].find { |k| k['id'] == p['id'] }
          next unless card
          c['backlog'].reject! { |k| k['id'] == p['id'] }
          rr = release_risk(g, c, card, p['fast'], c['overtime'])
          c['active'] << { 'card' => card, 'left' => card['dur'], 'fast' => !!p['fast'], 'risk' => rr, 'started' => g['round'] }
        end
        still = []
        c['active'].each do |a|
          if paused_ids.include?(a['card']['id']) && a['started'] != g['round']
            a['paused'] = true
            still << a
            next
          end
          a['paused'] = false
          a['left'] -= 1
          if a['left'] > 0
            still << a
            next
          end
          if !a['delayed'] && rand_f(g) < a['risk']['delay']
            a['delayed'] = true
            a['left'] = 1
            still << a
            rel << { 'card' => a['card'], 'delayed' => true }
            next
          end
          bug = rand_f(g) < a['risk']['bug']
          eff = a['card']['real'] * (bug ? 0.5 : 1.0)
          apply_card(c, a['card'], eff)
          c['td'] = clamp(c['td'] + (a['fast'] ? a['card']['cost'] * 1.4 : a['card']['cost'] * 0.25), 0.0, 100.0)
          if bug
            c['bugs'] += 1.5
            add_mod(g, c, 'churn', 1.12, 2, "Баги в релизе «#{a['card']['t']}»")
            c['team'].each { |m| m['morale'] = clamp(m['morale'] - 2, 5.0, 100.0) }
          else
            c['team'].each { |m| m['morale'] = clamp(m['morale'] + 2, 5.0, 100.0) }
          end
          lo_m, hi_m = [a['card']['lo'], a['card']['hi']].minmax
          in_range = eff >= lo_m - 1e-9 && eff <= hi_m + 1e-9
          rel << { 'card' => a['card'], 'eff' => eff, 'bug' => bug, 'fast' => a['fast'], 'inRange' => in_range }
          c['released'] << { 'r' => g['round'], 't' => a['card']['t'], 'm' => a['card']['m'], 'eff' => eff, 'bug' => bug, 'lo' => a['card']['lo'], 'hi' => a['card']['hi'] }
          c['rep']['releases'] << { 'r' => g['round'], 't' => a['card']['t'], 'm' => a['card']['m'], 'eff' => eff, 'bug' => bug, 'lo' => a['card']['lo'], 'hi' => a['card']['hi'], 'conf' => a['card']['conf'] }
          g['feed'] << { 'r' => g['round'], 'kind' => 'release', 'co' => c['id'], 't' => "#{c['name']} выпустила «#{a['card']['t']}»#{bug ? ' (с багами)' : ''}" }
        end
        c['active'] = still
        c['rels'] = rel
        if c['overtime']
          c['otStreak'] += 1
          c['team'].each { |m| m['morale'] = clamp(m['morale'] - (m['trait'] == 'calm' ? 4 : 7), 5.0, 100.0) }
        else
          c['otStreak'] = 0
        end
      end

      # 4. спрос
      segs = g['market']['segs']
      tot_cust = segs.map { |s| sum(comps) { |c| customers(c, s['i']) } }
      comps.each do |c|
        c['reachSeg'] = [0.0, 0.0, 0.0, 0.0]
        c['searchSeg'] = [0.0, 0.0, 0.0, 0.0]
        c['reachTot'] = 0.0
        data['channels'].each_with_index do |ch, ci|
          now = ch_reach(g, c, ch, c['ch'][ch['id']])
          eff = now * (1.0 - ch['lag']) + (c['carry'][ch['id']] || 0.0)
          c['carry'][ch['id']] = now * ch['lag']
          c['brand'] = clamp(c['brand'] + c['ch'][ch['id']] / 1000.0 * ch['brand'] * 0.35, 0.0, 100.0)
          w = segs.map { |s| c['segOpen'][s['i']] ? s['aff'][ci] * s['size'] : 0.0 }
          w_tot = sum(w)
          if w_tot > 0
            segs.each_with_index do |_s, i|
              x = eff * w[i] / w_tot
              c['reachSeg'][i] += x
              c['searchSeg'][i] += x if ch['id'] == 'search'
            end
          end
          c['reachTot'] += eff
        end
        if c['slotReach'] > 0
          w2 = segs.map { |s| c['segOpen'][s['i']] ? s['size'].to_f : 0.0 }
          w2_tot = sum(w2)
          segs.each_with_index { |_s, i| c['reachSeg'][i] += c['slotReach'] * w2[i] / w2_tot if w2_tot > 0 }
          c['reachTot'] += c['slotReach']
        end
        c['nps'] = nps_of(g, c)
        c['aw'] = segs.each_with_index.map do |s, i|
          next 0.0 unless c['segOpen'][i]
          ad = 1.0 - Math.exp(-c['reachSeg'][i] / (s['size'] * 0.45))
          br = c['brand'] / 260.0
          wom = [0.3, customers(c, i) / s['size'].to_f * 2.5 * (0.5 + c['nps'] / 100.0)].min
          1.0 - (1.0 - ad) * (1.0 - br) * (1.0 - [0.0, wom].max)
        end
      end

      a0 = Math.exp(0.3)
      seg_res = segs.map { {} }
      segs.each_with_index do |s, i|
        next unless s['open']
        pot = [0.0, s['size'] - tot_cust[i]].max
        in_m = pot * p_info['inMarket'] * season * mod_mul(g, nil, 'demand') * sp
        u_map = {}
        comps.each { |c| u_map[c['id']] = utility(g, c, s) if c['segOpen'][i] }
        sum_aw_a = sum(comps) { |c| u_map[c['id']] ? c['aw'][i] * u_map[c['id']]['A'] : 0.0 }
        comps.each do |c|
          next unless u_map[c['id']]
          u = u_map[c['id']]
          others = sum_aw_a - c['aw'][i] * u['A']
          share = u['A'] / (a0 + u['A'] + others)
          reach = in_m * c['aw'][i]
          interest = reach * share
          intent = c['reachSeg'][i] > 0 ? c['searchSeg'][i] / c['reachSeg'][i] * 0.25 : 0.0
          trial_r = clamp(p_info['trial'] * (0.6 + 0.8 * c['u'] / 100.0) * (1.0 + c['convP'] + intent) * mod_mul(g, c, 'conv'), 0.0, 0.95)
          pay_r = clamp(p_info['pay'] * (0.6 + 0.8 * c['q'] / 100.0), 0.0, 0.95)
          trial = interest * trial_r
          paid = trial * pay_r
          seg_res[i][c['id']] = { 'inM' => in_m, 'reach' => reach, 'interest' => interest, 'trial' => trial, 'paid' => paid, 'share' => share, 'U' => u }
        end
        avg_hash = {}
        %w[price q u brand fit].each do |k|
          cnt_k = 0
          val_k = 0.0
          comps.each do |c|
            if u_map[c['id']]
              val_k += u_map[c['id']]['parts'][k]
              cnt_k += 1
            end
          end
          avg_hash[k] = cnt_k > 0 ? val_k / cnt_k : 0.0
        end
        seg_res[i]['_avg'] = avg_hash
        seg_res[i]['_aw'] = comps.empty? ? 0.0 : sum(comps) { |c| c['aw'][i] || 0.0 } / comps.length.to_f
      end

      # 5. отток, мощности, продажи, выручка
      best_u = segs.each_with_index.map do |_s, i|
        m_u = -99.0
        comps.each do |c|
          r = seg_res[i][c['id']]
          m_u = r['U']['U'] if r && r['U']['U'] > m_u
        end
        m_u
      end

      comps.each do |c|
        f = c['flow']
        cust_start = customers(c)
        sups = c['team'].count { |m| m['role'] == 'sup' }
        sup_cap = (cfg['founderSupport'] + sups * cfg['supportPerPerson']) * (1.0 + c['capxP'])
        sup_f = cust_start > sup_cap ? clamp(1.0 + 0.5 * (cust_start / sup_cap - 1.0), 1.0, 3.0) : 1.0
        hike = c['price'] > c['prevPrice'] * 1.03 ? 1.0 + (c['price'] / c['prevPrice'] - 1.0) * 1.5 : 1.0
        outage = c['td'] > cfg['techDebtOutage'] && rand_f(g) < 0.3
        if outage
          add_mod(g, c, 'churn', 1.25, 1, 'Сбой из-за бардака в коде')
          c['brand'] = clamp(c['brand'] - 3, 0.0, 100.0)
          g['feed'] << { 'r' => g['round'], 'kind' => 'outage', 'co' => c['id'], 't' => "#{c['name']}: крупный сбой продукта!" }
        end

        churned = 0.0
        churn_by = [0.0, 0.0, 0.0, 0.0]
        retained_seg = [0.0, 0.0, 0.0, 0.0]
        base_rate = p_info['churn'] * Math.exp(-(c['q'] - 50.0) / 60.0) * Math.exp(-(c['u'] - 50.0) / 80.0) * (1.0 - c['churnP']) * mod_mul(g, c, 'churn') * sup_f * hike
        c['cohorts'].each_with_index do |co, i|
          r = seg_res[i][c['id']]
          comp = r ? clamp(1.0 + 0.25 * (best_u[i] - r['U']['U']), 0.85, 1.5) : 1.0
          co.each do |x|
            rate = clamp(base_rate * comp * (g['round'] - x['r'] <= 1 ? 1.4 : 1.0), p_info['churn'] * 0.3, 0.6)
            lost_x = x['n'] * rate
            x['n'] -= lost_x
            churned += lost_x
            churn_by[i] += lost_x
          end
          retained_seg[i] = sum(co) { |x| x['n'] }
        end

        retained = sum(retained_seg)
        paid_seg = segs.each_with_index.map { |_s, i| (r = seg_res[i][c['id']]) ? r['paid'] : 0.0 }
        want_new = sum(paid_seg)
        fill = 1.0
        lost = 0.0
        util = 0.0
        orders = 0.0
        served = 0.0
        capx = 1.0 + c['capxP']
        season_rep = Math.sqrt(season)
        prices = segs.map { |s| seg_price(c, s) * (1.0 + c['arpuP']) }
        rev = 0.0

        if p_info['t'] == 'sub'
          cap_u = c['units'] * p_info['unit']['per'] * capx
          allowed = [0.0, cap_u - retained].max
          fill = want_new > 0 ? [1.0, allowed / want_new].min : 1.0
          lost = want_new * (1.0 - fill)
          util = cap_u > 0 ? (retained + want_new * fill) / cap_u : 1.0
          c['q'] = clamp(c['q'] - 1.5, 5.0, 100.0) if util > 0.92
        elsif p_info['t'] == 'inv'
          orders = want_new + retained * p_info['repeat'] * season_rep
          avail = c['stock']
          served = [orders, avail].min
          fill = orders > 0 ? served / orders : 1.0
          lost = orders - served
          util = fill
        else
          orders = want_new * p_info['freq'] * 0.5 + retained * p_info['freq'] * season_rep
          cap_o = c['units'] * p_info['unit']['per'] * capx
          served = [orders, cap_o].min
          fill = orders > 0 ? served / orders : 1.0
          lost = orders - served
          util = cap_o > 0 ? orders / cap_o : 1.0
        end

        new_seg = paid_seg.map { |p| p * fill }
        new_seg.each_with_index { |n, i| c['cohorts'][i] << { 'r' => g['round'], 'n' => n } if n > 0.01 }
        add_mod(g, c, 'churn', 1.0 + (1.0 - fill) * 0.5, 1, 'Дефицит: клиенты не дождались') if p_info['t'] != 'sub' && fill < 0.95

        if p_info['t'] == 'sub'
          segs.each_with_index { |_s, i| rev += (retained_seg[i] + new_seg[i]) * prices[i] }
          f['infra'] = c['units'] * p_info['unit']['cost'] + (retained + sum(new_seg)) * p_info['perUser']
        else
          segs.each_with_index do |_s, i|
            o = p_info['t'] == 'inv' ? paid_seg[i] + retained_seg[i] * p_info['repeat'] * season_rep : paid_seg[i] * p_info['freq'] * 0.5 + retained_seg[i] * p_info['freq'] * season_rep
            rev += o * fill * prices[i]
          end
          if p_info['t'] == 'inv'
            ret_u = served * p_info['returns'] * (1.2 - c['q'] / 100.0)
            f['ret'] = ret_u * (rev / [1.0, served].max)
            c['stock'] = [0.0, c['stock'] - served + ret_u * 0.5].max
            f['cogs'] = (served - ret_u * 0.5) * c['stockCost']
            f['infra'] = served * p_info['perOrder'] + c['stock'] * c['stockCost'] * p_info['holding']
            if p_info['obsolete'] && p_info['obsolete'] > 0
              wo = c['stock'] * p_info['obsolete']
              f['writeoff'] = wo * c['stockCost']
              c['stock'] = [0.0, c['stock'] - wo].max
            end
          else
            f['infra'] = c['units'] * p_info['unit']['cost'] + served * p_info['perOrder']
          end
        end

        f['license'] = p_info['license'] if p_info['license']
        if c['tender'] && c['tender'] > 0
          f['tender'] = c['tender']
          c['tender'] = 0.0
        end
        f['rev'] = rev + f['tender']

        f['sal'] = sum(c['team']) { |m| m['sal'] }
        f['rent'] = cfg['rentBase'] + cfg['rentPerEmployee'] * c['team'].length
        collect_now = (rev - f['ret']) * 0.9 + c['recv']
        c['recv'] = (rev - f['ret']) * 0.1 + f['tender']
        f['collected'] = collect_now
        c['cash'] += collect_now - f['sal'] - f['rent'] - f['infra'] - f['license']

        c['loans'].each do |l|
          it = l['bal'] * l['rate']
          pr = [l['bal'], [0.0, l['pay'] - it].max].min
          f['interest'] += it
          f['principal'] += pr
          l['bal'] -= pr
          l['left'] -= 1
          c['cash'] -= it + pr
        end
        c['loans'] = c['loans'].select do |l|
          if l['bal'] > 1 && l['left'] > 0
            true
          elsif l['bal'] > 1
            c['cash'] -= l['bal']
            f['principal'] += l['bal']
            false
          else
            false
          end
        end
        if c['cash'] < 0
          od = -c['cash'] * cfg['overdraftRate']
          f['interest'] += od
          c['cash'] -= od
        end

        gross = f['rev'] - f['ret'] - f['cogs'] - f['infra'] - f['license']
        opex = f['sal'] + f['rent'] + f['mkt'] + f['research'] + f['other'] + f['hire'] + f['sever'] + f['unitFee'] + f['entry'] + f['bet'] + f['bids'] + f['writeoff']
        op = gross - opex + f['otherIn'] - f['interest']

        c['brand'] = clamp(c['brand'] * (1.0 - cfg['brandDecay']) + 10.0 * cfg['brandDecay'], 0.0, 100.0)
        c['q'] = clamp(c['q'] - cfg['qualityDrift'] - (c['td'] > cfg['techDebtCap'] ? 1.0 : 0.0), 5.0, 100.0)
        c['bugs'] = [0.0, c['bugs'] * 0.6 - 0.1].max
        c['priceMem'] = [0.0, c['priceMem'] - 0.12].max
        avg_mor = sum(c['team']) { |m| m['morale'] } / [1, c['team'].length].max.to_f
        quits = []
        has_team_trait = c['team'].count { |x| x['trait'] == 'team' }
        c['team'].each do |m|
          team_bonus = (has_team_trait > (m['trait'] == 'team' ? 1 : 0)) ? 0.6 : 0.0
          m['morale'] = clamp(m['morale'] + (62.0 + (c['mgmt'] - 60.0) * 0.25 - m['morale']) * 0.12 + team_bonus, 5.0, 100.0)
          m['newbie'] -= 1 if m['newbie'].to_i > 0
          m['skill'] = clamp(m['skill'] + 1, 1, 5) if rand_f(g) < (m['trait'] == 'amb' ? 0.06 : 0.035)
          quits << m if m['morale'] < 30 && rand_f(g) < (m['trait'] == 'amb' ? 0.35 : 0.22)
        end
        if c['otStreak'] >= 2
          dv = c['team'].select { |m| m['role'] == 'dev' }
          if !dv.empty? && rand_f(g) < 0.4
            bm = pick(g, dv)
            bm['morale'] = clamp(bm['morale'] - 18, 5.0, 100.0)
            c['queued'] << burnout_item(g, c, bm)
          end
        end
        quits.each do |m|
          next if c['team'].length <= cfg['minTeam']
          c['team'].delete(m)
          g['feed'] << { 'r' => g['round'], 'kind' => 'team', 'co' => c['id'], 't' => "#{c['name']}: #{m['n']} уволился(ась) из-за низкого настроения" }
          c['team'].each { |x| x['morale'] = clamp(x['morale'] - 3, 5.0, 100.0) }
        end
        c['team'].each { |m| m['morale'] = clamp(m['morale'] - 3, 5.0, 100.0) } if c['cash'] < 0

        cust_end = customers(c)
        new_tot = sum(new_seg)
        arpu = cust_end > 0 ? (rev - f['ret']) / [1.0, cust_end].max : c['price']
        gm = f['rev'] > 0 ? gross / f['rev'] : 0.0
        churn_rate = cust_start > 0 ? churned / cust_start : 0.0
        cac = new_tot > 0 ? f['mkt'] / new_tot : 0.0
        ltv = churn_rate > 0 ? arpu * [0.0, gm].max / [0.01, churn_rate].max : arpu * [0.0, gm].max * 24.0
        c['lastFlow'] = f
        c['lastNums'] = {
          'segRes' => segs.each_with_index.map { |_s, i| seg_res[i][c['id']] },
          'newSeg' => new_seg, 'churnBy' => churn_by, 'lostDemand' => lost,
          'fill' => fill, 'util' => util, 'supF' => sup_f, 'hike' => hike,
          'outage' => outage, 'orders' => orders, 'served' => served
        }
        h = {
          'r' => g['round'], 'month' => mon, 'cash' => c['cash'], 'rev' => f['rev'], 'op' => op,
          'gross' => gross, 'gm' => gm, 'cust' => cust_end, 'custStart' => cust_start,
          'new' => new_tot, 'churned' => churned, 'churnRate' => churn_rate,
          'segCust' => c['cohorts'].map { |co| sum(co) { |x| x['n'] } },
          'nps' => c['nps'], 'q' => c['q'], 'u' => c['u'], 'brand' => c['brand'], 'td' => c['td'],
          'morale' => avg_mor, 'mkt' => f['mkt'], 'cac' => cac, 'ltv' => ltv, 'arpu' => arpu,
          'payback' => (arpu * gm > 0 ? cac / (arpu * gm) : 0.0),
          'lost' => lost, 'fill' => fill, 'util' => util, 'price' => c['price'],
          'reach' => sum(segs.each_with_index.map { |_s, i| (r = seg_res[i][c['id']]) ? r['reach'] : 0.0 }),
          'interest' => sum(segs.each_with_index.map { |_s, i| (r = seg_res[i][c['id']]) ? r['interest'] : 0.0 }),
          'trial' => sum(segs.each_with_index.map { |_s, i| (r = seg_res[i][c['id']]) ? r['trial'] : 0.0 }),
          'paid' => want_new, 'flow' => clone_obj(f), 'debt' => debt(c), 'mgmt' => c['mgmt'],
          'team' => c['team'].length, 'stock' => c['stock'], 'units' => c['units'], 'equity' => c['equity']
        }
        c['hist'] << h
        c['period'] = { 'other' => 0.0, 'otherIn' => 0.0, 'inv' => 0.0, 'sever' => 0.0, 'list' => [] }
      end

      all_c = sum(comps) { |c| customers(c) }
      comps.each { |c| c['hist'][-1]['share'] = all_c > 0 ? customers(c) / all_c : 0.0 }

      # исследования
      comps.each do |c|
        c['research']['pending'].each do |p|
          next if p['ready'] > g['round'] + 1 || p['done']
          if p['type'] != 'ab'
            p['done'] = true
            case p['type']
            when 'survey'
              c['research']['survey'] = {
                'r' => g['round'] + 1, 'until' => g['round'] + 4,
                'segs' => g['market']['segs'].map do |s|
                  { 'n' => s['n'], 'size' => s['size'], 'pot' => [0.0, s['size'] - sum(alive(g)) { |x| customers(x, s['i']) }].max, 'sens' => seg_sens(g, s), 'open' => s['open'] }
                end
              }
            when 'comp'
              c['research']['comp'] = {
                'r' => g['round'] + 1, 'until' => g['round'] + 4,
                'data' => alive(g).reject { |x| x == c }.map do |x|
                  {
                    'id' => x['id'], 'name' => x['name'], 'cash' => x['cash'],
                    'mkt' => (!x['hist'].empty? ? x['hist'][-1]['mkt'] : 0.0),
                    'morale' => sum(x['team']) { |m| m['morale'] } / [1, x['team'].length].max.to_f,
                    'team' => x['team'].length, 'debt' => debt(x),
                    'active' => x['active'].map { |a| a['card']['t'] }, 'strat' => x['strat']
                  }
                end
              }
            when 'price'
              c['research']['price'] = { 'r' => g['round'] + 1, 'until' => g['round'] + 4, 'pts' => price_test(g, c) }
            end
          end
        end
        c['research']['pending'].reject! { |p| p['done'] }
      end

      comps.each do |c|
        check_kpi(g, c)
        c['board'] -= 1 if c['board'] > 0
      end

      comps.each do |c|
        lim = overdraft_limit(g, c)
        if c['cash'] < -lim
          if c['crisis'] != 0
            go_bankrupt(g, c, bankrupt_cause(g, c))
          else
            c['crisis'] = 1
            g['feed'] << { 'r' => g['round'], 'kind' => 'crisis', 'co' => c['id'], 't' => "#{c['name']} в кризисе: денег на счёте нет!" }
          end
        elsif c['crisis'] != 0
          c['crisis'] = 0
          g['feed'] << { 'r' => g['round'], 'kind' => 'crisis', 'co' => c['id'], 't' => "#{c['name']} вышла из кризиса!" }
        end
      end

      hunter = comps.find { |c| c['strat'] == 'growth' && c['cash'] > 60000 }
      if hunter && rand_f(g) < 0.18
        victims = comps.select { |c| c != hunter && !c['dead'] }
        v = pick(g, victims)
        if v
          top = v['team'].find { |m| m['skill'] >= 4 }
          v['queued'] << poach_item(g, v, top, hunter) if top
        end
      end

      comps.each { |c| res['per'][c['id']] = explain(g, c, start_state[c['id']], seg_res, res) }
      comps.each { |c| AI.learn(g, c) unless c['human'] }
      res['lines'] = AI.lines(g, res, start_state)
      res['lines'].each { |l| g['feed'] << { 'r' => g['round'], 'kind' => 'line', 'co' => l['co'], 't' => "«#{l['t']}»" } }
      res['rank'] = rank_list(g).map { |c| { 'id' => c['id'], 'val' => valuation(g, c), 'prev' => start_state[c['id']] ? start_state[c['id']]['rank'] : nil } }
      g['results'] = res
      g['market']['events'] = g['market']['events'].select { |e| e['until'] > g['round'] }
      g['market']['priceIdx'] = [0.0, g['market']['priceIdx'] - 0.03].max

      al2 = alive(g)
      unless al2.empty?
        g['market']['qAvg'] = sum(al2) { |x| x['q'] } / al2.length.to_f
        g['market']['uAvg'] = sum(al2) { |x| x['u'] } / al2.length.to_f
        g['market']['bAvg'] = sum(al2) { |x| x['brand'] } / al2.length.to_f
      end
      g['market']['segs'].each { |s| s['size'] = (s['size'] * (1.0 + s['growth'])).round }
      res
    end

    def self.burnout_item(g, _c, m)
      id = g['cid']
      g['cid'] += 1
      fn = m['n'].split(' ')[0]
      {
        'id' => "bo#{id}", 'kind' => 'story', 'from' => "#{m['n']} · #{data['roles'][m['role']]['n']}",
        'title' => 'Выгорание сотрудника', 'emp' => m['id'], 'req' => true,
        'text' => "#{fn} работает без выходных уже второй месяц, срывается в чате и вот-вот уйдёт.",
        'opts' => [
          { 't' => 'Отправить в оплачиваемый отпуск', 'd' => 'Чуть меньше сил, настроение +30', 'fx' => { 'cash' => -m['sal'], 'moraleOne' => 30, 'cap' => [0.88, 1] } },
          { 't' => 'Убрать переработки со всей команды', 'fx' => { 'morale' => 6, 'mgmt' => 2 } },
          { 't' => 'Попросить потерпеть до релиза', 'fx' => { 'mgmt' => -2 }, 'risk' => { 'p' => 0.45, 'fx' => { 'quit' => 1 }, 'msg' => "#{fn} уволился(ась)" } }
        ]
      }
    end

    def self.poach_item(g, _c, m, hunter)
      id = g['cid']
      g['cid'] += 1
      fn = m['n'].split(' ')[0]
      {
        'id' => "pp#{id}", 'kind' => 'story', 'from' => "#{m['n']} · #{data['roles'][m['role']]['n']}",
        'title' => "Переманивают в «#{hunter['name']}»!", 'emp' => m['id'], 'req' => true,
        'text' => "#{fn} получил(а) предложение от конкурента на треть выше текущей зарплаты.",
        'opts' => [
          { 't' => 'Поднять зарплату на 25%', 'd' => 'Дороже каждый месяц, настроение +15', 'fx' => { 'raise' => 0.25, 'moraleOne' => 15 } },
          { 't' => 'Дать больше ответственности (лидство)', 'd' => 'Риск ухода 35%', 'fx' => { 'moraleOne' => 8, 'mgmt' => 2 }, 'risk' => { 'p' => 0.35, 'fx' => { 'quit' => 1 }, 'msg' => 'Не сработало: сотрудник ушёл к конкуренту' } },
          { 't' => 'Отпустить и пожелать удачи', 'fx' => { 'quit' => 1, 'morale' => -4 } }
        ]
      }
    end

    def self.bankrupt_cause(_g, c)
      h = c['hist'].last(4)
      f = { 'sal' => 0.0, 'mkt' => 0.0, 'other' => 0.0, 'stock' => 0.0, 'debt' => 0.0, 'rev' => 0.0, 'gross' => 0.0 }
      h.each do |x|
        fl = x['flow']
        f['sal'] += fl['sal'] + fl['rent']
        f['mkt'] += fl['mkt']
        f['other'] += fl['other'] + fl['bids'] + fl['bet'] + fl['entry']
        f['stock'] += fl['stockBuy'] + fl['writeoff']
        f['debt'] += fl['interest'] + fl['principal']
        f['rev'] += x['rev']
        f['gross'] += x['gross']
      end
      causes = []
      causes << 'реклама съедала больше 60% выручки' if f['mkt'] > f['rev'] * 0.6
      causes << 'зарплаты и аренда превышали валовую прибыль' if f['sal'] > f['gross']
      causes << 'низкая маржа с каждой продажи' if f['gross'] < f['rev'] * 0.2
      causes << 'слишком большие закупки или потери на складе' if f['stock'] > f['rev'] * 0.5
      causes << 'тяжёлые обязательные платежи по кредитам' if f['debt'] > f['rev'] * 0.3
      causes << 'дорогие разовые траты (ставки, аукционы, экспансия)' if f['other'] > f['rev'] * 0.3
      causes << 'выручка не покрывала постоянные расходы' if causes.empty?
      causes
    end

    def self.price_test(g, c)
      s = g['market']['segs'][0]
      base = c['price']
      u0 = utility(g, c, s)
      [0.85, 1.0, 1.15].map do |m|
        u = utility(g, c, s, { 'price' => base * m * (1.0 - c['discount']) * (c['tiers'] ? s['tier'] : 1.0) })
        { 'price' => base * m, 'rel' => Math.exp(u['U'] - u0['U']) }
      end
    end

    def self.explain(g, c, s0, seg_res, res)
      h = c['hist'][-1]
      segs = g['market']['segs']
      n = c['lastNums']
      f = h['flow']
      drivers = []

      %w[price q u brand fit].each do |k|
        imp = 0.0
        segs.each_with_index do |_s, i|
          r = seg_res[i][c['id']]
          next unless r
          delta = r['U']['parts'][k] - seg_res[i]['_avg'][k]
          cf = r['paid'] * n['fill'] * Math.exp(-delta * (1.0 - r['share']))
          imp += r['paid'] * n['fill'] - cf
        end
        drivers << { 'k' => k, 'imp' => imp }
      end

      aw_imp = 0.0
      segs.each_with_index do |_s, i|
        r = seg_res[i][c['id']]
        next if r.nil? || c['aw'][i].to_f == 0.0
        avg = seg_res[i]['_aw']
        aw_imp += r['paid'] * n['fill'] * (1.0 - avg / c['aw'][i])
      end
      drivers << { 'k' => 'aw', 'imp' => aw_imp }

      p_info = params(g)
      normal_churn = h['custStart'] * p_info['churn']
      drivers << { 'k' => 'churn', 'imp' => -(h['churned'] - normal_churn) }
      if n['lostDemand'] > 1
        div = [1.0, (p_info['t'] == 'inv' ? 1.0 + p_info['repeat'].to_f : (p_info['freq'] || 1.0).to_f)].max
        cap_imp = p_info['t'] == 'sub' ? n['lostDemand'] : n['lostDemand'] / div
        drivers << { 'k' => 'cap', 'imp' => -cap_imp }
      end
      drivers.sort_by! { |d| -d['imp'].abs }

      rivals = alive(g).reject { |x| x == c }
      avg_price = rivals.empty? ? c['price'] : sum(rivals) { |x| x['price'] } / rivals.length.to_f

      phrase = lambda do |d|
        v = d['imp'].abs.round
        plus = d['imp'] >= 0
        case d['k']
        when 'price'
          if c['price'] < avg_price
            "Цена ниже рынка (#{fmt(c['price'])} против #{fmt(avg_price)}) #{plus ? "привела примерно +#{v} клиентов" : "не помогла (−#{v})"}"
          else
            "Цена выше рынка (#{fmt(c['price'])} против #{fmt(avg_price)}) #{plus ? "не помешала: продукт оценили (+#{v})" : "отпугнула примерно #{v} клиентов"}"
          end
        when 'q' then "Качество продукта (#{c['q'].round}/100) #{plus ? 'привело' : 'стоило'} около #{v} клиентов"
        when 'u' then "Удобство (#{c['u'].round}/100) #{plus ? 'добавило' : 'отняло'} около #{v} клиентов"
        when 'brand' then "Бренд (#{c['brand'].round}/100) #{plus ? 'привлёк' : 'отнял'} около #{v} клиентов"
        when 'fit' then "Попадание в запросы аудитории #{plus ? 'дало' : 'отняло'} около #{v} клиентов"
        when 'aw' then "Реклама и узнаваемость #{plus ? 'выше' : 'ниже'} рынка: #{plus ? '+' : '−'}#{v} клиентов"
        when 'churn'
          if plus
            "Отток ниже обычного: удержали около #{v} клиентов"
          else
            reason = n['outage'] ? ' (сбой продукта)' : n['supF'] > 1.05 ? ' (поддержка не успевала)' : n['hike'] > 1.01 ? ' (резко подняли цену)' : c['bugs'] > 0.5 ? ' (баги после релиза)' : ''
            "Ушло больше обычного: потеряно ~#{v} клиентов#{reason}"
          end
        when 'cap' then "Не хватило #{p_info['t'] == 'inv' ? 'товара на складе' : 'мощностей'}: упущено ~#{v} заказов"
        else ''
        end
      end

      top = drivers.select { |d| d['imp'].abs >= 1.0 }.first(4).map { |d| { 'k' => d['k'], 'imp' => d['imp'], 't' => phrase.call(d), 'cat' => CAT[d['k']] } }
      cash_steps = [
        { 'n' => 'Поступило от клиентов', 'v' => f['collected'] },
        { 'n' => 'Зарплаты и офис', 'v' => -(f['sal'] + f['rent']) },
        { 'n' => 'Реклама', 'v' => -f['mkt'] },
        { 'n' => (p_info['t'] == 'inv' ? 'Закупки товара' : p_info['t'] == 'sub' ? 'Серверы' : 'Мощности и заказы'), 'v' => -(f['stockBuy'] + (p_info['t'] == 'inv' ? f['infra'] : f['infra'] + f['unitFee'])) },
        { 'n' => 'Исследования, найм и прочее', 'v' => -(f['research'] + f['hire'] + f['sever'] + f['other'] + f['entry'] + f['bet'] + f['license'] + (p_info['t'] == 'inv' ? f['unitFee'] : 0.0)) + f['otherIn'] },
        { 'n' => 'Ставки на аукционах', 'v' => -f['bids'] },
        { 'n' => 'Кредиты и проценты', 'v' => f['loanIn'] - f['interest'] - f['principal'] },
        { 'n' => 'Инвестиции', 'v' => f['invIn'] }
      ].select { |x| x['v'].abs >= 1.0 }

      main = drivers[0]
      opts = []
      if main && main['imp'].abs >= 2.0
        opts << { 't' => concl_text(main, true), 'ok' => true, 'cat' => CAT[main['k']] }
      else
        opts << { 't' => 'Изменения пока небольшие — продолжаем держать курс и собирать данные', 'ok' => true, 'cat' => 'Аналитика' }
      end
      weak = drivers.reverse.select { |d| d != main && d['imp'].abs < (main ? main['imp'].abs : 1.0) * 0.4 }
      weak.first(2).each { |d| opts << { 't' => concl_text(d, false), 'ok' => false, 'cat' => CAT[d['k']] } }
      opts << { 't' => 'Результат месяца — чистая случайность, решения почти не влияют', 'ok' => false, 'cat' => 'Аналитика' } while opts.length < 3
      opts = shuffle(g, opts)

      {
        'cust0' => s0['cust'], 'cust1' => h['cust'], 'newC' => h['new'], 'churned' => h['churned'],
        'cash0' => s0['cash'], 'cash1' => c['cash'], 'op' => h['op'], 'rev' => h['rev'],
        'drivers' => top, 'cashSteps' => cash_steps, 'releases' => c['rels'] || [], 'concl' => opts,
        'segNew' => n['newSeg'], 'lost' => n['lostDemand'], 'fill' => n['fill'], 'util' => n['util'],
        'val0' => s0['val'], 'val1' => valuation(g, c),
        'events' => res['events'].select { |e| e['targets'].include?(c['id']) || e['targets'].empty? || e['targets'].length == alive(g).length }
      }
    end

    def self.concl_text(d, _ok)
      case d['k']
      when 'price' then d['imp'] >= 0 ? 'Главное в месяце — цена: она привлекла больше людей, чем у соперников' : 'Главная проблема месяца — цена: для текущих качеств она слишком высокая'
      when 'q' then d['imp'] >= 0 ? 'Решило качество продукта: люди выбрали нас за надёжность' : 'Подвело качество: продукт пока слабее конкурентов'
      when 'u' then d['imp'] >= 0 ? 'Решило удобство: пользоваться сервисом проще, чем у других' : 'Подвело удобство: продукт сложнее, чем у соперников'
      when 'brand' then d['imp'] >= 0 ? 'Сработал бренд: нам доверяют больше конкурентов' : 'Не хватило бренда и доверия на фоне конкурентов'
      when 'fit' then d['imp'] >= 0 ? 'Мы точно попали в запросы нашей аудитории' : 'Продукт пока слабо попадает в задачи сегментов'
      when 'aw' then d['imp'] >= 0 ? 'Сработала реклама: о нас узнало больше людей, чем о соперниках' : 'Мало рекламы: о нас почти не знали'
      when 'churn' then d['imp'] >= 0 ? 'Отлично удержали клиентов: ушло меньше обычного' : 'Главная беда месяца — высокий отток клиентов'
      when 'cap' then 'Главная проблема — не хватило мощностей или товара на складе под спрос'
      else ''
      end
    end

    def self.choose_conclusion(g, c, idx)
      r = g['results'] && g['results']['per'][c['id']]
      return nil if r.nil? || !r['picked'].nil?
      r['picked'] = idx
      o = r['concl'][idx]
      return nil unless o
      if o['ok']
        c['mgmt'] = clamp(c['mgmt'] + 2, 0.0, 100.0)
        c['rep']['skills'][o['cat']] = (c['rep']['skills'][o['cat']] || 0) + 1
      end
      c['rep']['conclusions'] << { 'r' => g['round'], 'ok' => o['ok'], 't' => o['t'], 'cat' => o['cat'] }
      o
    end

    def self.rank_list(g)
      g['companies'].sort_by { |c| [c['dead'] ? 1 : 0, -valuation(g, c)] }
    end

    def self.rank_of(g, c)
      (rank_list(g).index(c) || 0) + 1
    end

    def self.next_round(g)
      if g['round'] >= g['N']
        g['finished'] = true
        return
      end
      g['round'] += 1
      prepare_round(g)
    end

    def self.humans_alive(g)
      g['companies'].select { |c| c['human'] && !c['dead'] }
    end

    def self.noisy(g, c, key, v, base = 0.25)
      cust = [40.0, customers(c)].max
      sv = (c['research']['survey'] && c['research']['survey']['until'] >= g['round']) ? 0.45 : 1.0
      w = base * Math.sqrt(300.0 / cust) * sv
      z = hash_f("#{g['seed']}:#{g['round']}:#{c['id']}:#{key}") * 2.0 - 1.0
      mid = v * (1.0 + z * w * 0.6)
      { 'lo' => mid * (1.0 - w), 'hi' => mid * (1.0 + w), 'mid' => mid, 'w' => w }
    end

    def self.voices(g, c)
      out = []
      segs = g['market']['segs']
      n = c['lastNums']
      return [{ 'seg' => segs[0]['n'], 't' => 'Интересный продукт! Посмотрим, как будет развиваться дальше.', 'bad' => false }] unless n
      al = alive(g)
      segs.each_with_index do |s, i|
        r = n['segRes'][i]
        next unless r
        parts = r['U']['parts']
        worst = %w[price q u brand].min_by { |k| parts[k] }
        best = %w[price q u brand].max_by { |k| parts[k] }
        rival = al.reject { |x| x == c }.max_by { |x| utility(g, x, s)['parts'][worst] }
        rn = rival ? rival['name'] : 'конкурентов'
        t_bad = {
          'price' => ["Дороговато. У «#{rn}» дешевле, а особой разницы не вижу.", 'Платить столько каждый месяц? Подумаю.'],
          'q' => ['Пару раз зависло в самый нужный момент.', "Работает, но «#{rn}» ощущается надёжнее."],
          'u' => ['Долго не мог понять, куда нажимать на старте.', 'Слишком много кнопок. Хочется проще!'],
          'brand' => ['Честно, впервые о вас слышу. Можно ли доверять?', "Друзья знают про «#{rn}», а про вас нет."]
        }
        t_good = {
          'price' => 'Отличная цена за такую пользу!',
          'q' => 'Всё работает чётко и без глюков.',
          'u' => 'Разобрался за минуту — супер понятно.',
          'brand' => 'Видел много крутых отзывов, поэтому пришёл!'
        }
        idx_v = (hash_f("#{g['round']}#{s['n']}#{c['id']}") * 2).floor % 2
        out << { 'seg' => s['n'], 't' => t_bad[worst][idx_v], 'k' => worst, 'bad' => true }
        out << { 'seg' => s['n'], 't' => t_good[best], 'k' => best, 'bad' => false } if parts[best] > 0.15
      end
      if n['lostDemand'] > 5
        msg_cap = params(g)['t'] == 'inv' ? 'Хотел купить, но товара нет в наличии! Взял у других.' : 'Не смог оформить заказ — всё перегружено.'
        out << { 'seg' => 'Все', 't' => msg_cap, 'k' => 'cap', 'bad' => true }
      end
      out << { 'seg' => 'Все', 't' => 'После недавнего обновления появились неприятные баги.', 'k' => 'bugs', 'bad' => true } if c['bugs'] > 0.8
      out.first(5)
    end

    def self.norm_eff(r)
      (r['eff'] || 0.0) / (SPAN[r['m']] || 1.0)
    end

    def self.eff_text(r)
      range_text({ 'lo' => r['eff'], 'hi' => r['eff'], 'm' => r['m'] }).split('…')[0]
    end

    def self.goal_met(g, c, id)
      h = c['hist']
      l = h[-1] || {}
      case id
      when 'top2' then rank_of(g, c) <= 2 && !c['dead']
      when 'share25' then (l['share'] || 0.0) >= 0.25
      when 'nps40' then (l['nps'] || 0) > 40
      when 'retention' then (l['churnRate'] || 1.0) < 0.05
      when 'noloans' then c['rep']['loans'] == 0
      when 'nolayoffs' then c['rep']['fires'] == 0
      when 'lowdebt' then c['td'] < 40
      when 'profit' then h.length >= 3 && h.last(3).all? { |x| x['op'] > 0 }
      when 'invest' then c['rep']['raised'] > 0
      when 'cash150' then c['cash'] > 150000
      else false
      end
    end

    def self.build_report(g, c)
      h = c['hist']
      l = h[-1] || {}
      f = h[0] || {}
      rank = rank_of(g, c)
      ranks = rank_list(g)
      rel = c['rep']['releases'].sort_by { |r| -norm_eff(r) }
      good = []
      bad = []
      rel.first(3).each do |r|
        good << "Релиз «#{r['t']}» (мес. #{r['r']}): #{METRIC_N[r['m']]} #{eff_text(r)}" if norm_eff(r) > 0 && !r['bug']
      end
      c['rep']['bets'].each do |b|
        (b['win'] ? good : bad) << "Ставка «#{b['n']}» (мес. #{b['r']}) — #{b['win'] ? 'выиграна' : "проиграна (−#{fmt(b['cost'])})"}"
      end
      rel.select { |r| r['bug'] }.first(3).each do |r|
        bad << "Релиз «#{r['t']}» (мес. #{r['r']}) вышел с багами — польза вдвое ниже"
      end
      rel.select do |r|
        lo_m, hi_m = [r['lo'], r['hi']].minmax
        !r['bug'] && r['eff'] < lo_m - 1e-9
      end.first(2).each do |r|
        bad << "«#{r['t']}»: сработало хуже прогноза (уверенность была #{r['conf']}%)"
      end
      bad << "Таймер фазы вышел #{c['rep']['timeouts']} раз(а): сработали ходы по умолчанию" if c['rep']['timeouts'] > 0

      errs = []
      lost_tot = sum(h) { |x| x['lost'] }
      errs << "Упущено около #{fmt(lost_tot)} заказов/клиентов из-за нехватки мощностей или товара" if lost_tot > 20
      sat_rounds = h.count { |x| x['mkt'] > 0 && x['cac'] > (x['ltv'] || 0) && x['r'] > 2 }
      errs << "#{sat_rounds} мес. привлечение 1 клиента (CAC) стоило дороже, чем он приносил (LTV)" if sat_rounds >= 3
      over = h.count { |x| x['fill'] > 0.999 && params(g)['t'] == 'inv' && x['stock'] > x['cust'] * 2.5 }
      errs << "Склад был переполнен #{over} мес.: деньги застряли в товаре" if over >= 3
      idle = h.count { |x| x['util'] < 0.55 && params(g)['t'] != 'inv' }
      errs << "Мощности простаивали #{idle} мес.: платили за пустые серверы/людей" if idle >= 4
      max_td = (h.map { |x| x['td'] } + [0]).max
      errs << "Бардак в коде доходил до #{max_td.round} — команда работала медленнее" if max_td > 60

      ev_impact = g['feed'].select { |x| x['kind'] == 'event' }.map { |x| "Месяц #{x['r']}: #{x['t'].gsub('⚡ ', '')}" }

      half = h.length / 2
      mix = lambda do |arr|
        t = { 'price' => 0.0, 'mkt' => 0.0, 'rev' => 0.0 }
        arr.each { |x| t['price'] += x['price']; t['mkt'] += x['mkt']; t['rev'] += x['rev'] }
        t['price'] /= [1, arr.length].max.to_f
        t
      end
      a_m = mix.call(h.first(half))
      b_m = mix.call(h.drop(half))
      strat = []
      if a_m['price'] > 0 && (b_m['price'] - a_m['price']).abs / a_m['price'] > 0.08
        strat << "Средняя цена #{b_m['price'] > a_m['price'] ? 'выросла' : 'снизилась'} с #{fmt(a_m['price'])} до #{fmt(b_m['price'])}"
      end
      if a_m['rev'] > 0 && b_m['rev'] > 0
        strat << "Доля рекламы в выручке: #{pct(a_m['mkt'] / a_m['rev'])} в первой половине игры, #{pct(b_m['mkt'] / b_m['rev'])} во второй"
      end
      rel_kinds = Hash.new(0)
      c['rep']['releases'].each { |r| rel_kinds[METRIC_N[r['m']]] += 1 }
      top_kinds = rel_kinds.sort_by { |_k, v| -v }.first(3).map(&:first)
      strat << "Главный фокус команды: #{top_kinds.join(', ')}" unless top_kinds.empty?

      rec = []
      rec << 'Отток выше нормы — в следующей игре раньше вложитесь в качество и поддержку.' if (l['churnRate'] || 0) > params(g)['churn']
      rec << 'Было много багов — не злоупотребляйте режимом «Быстро» и следите за бардаком в коде.' if c['rep']['releases'].count { |r| r['bug'] } >= 3
      rec << 'Покупайте мощности и товар на шаг вперёд, учитывая сезонность.' if lost_tot > 50
      rec << 'Не вливайте весь бюджет в один канал рекламы — отдача падает, лучше распределять.' if sat_rounds >= 3
      ok_c = c['rep']['conclusions'].count { |x| x['ok'] }
      rec << 'В разборе месяца обращайте внимание на главный фактор в цифрах.' if !c['rep']['conclusions'].empty? && ok_c.to_f / c['rep']['conclusions'].length < 0.5
      rec << 'Отличная игра! Попробуйте победить в другой стратегии — например, через премиум или низкую цену.' if rec.empty?

      goals = (g['goals'] || []).map do |id|
        go = data['goals'].find { |x| x['id'] == id } || {}
        { 'id' => id, 'n' => go['n'], 'ok' => goal_met(g, c, id) }
      end
      skills = c['rep']['skills'].map { |k, v| { 'n' => k, 'v' => v } }.sort_by { |x| -x['v'] }
      val = valuation(g, c)
      {
        'rank' => rank, 'total' => g['companies'].length, 'val' => val,
        'stake' => val * c['equity'] / 100.0, 'equity' => c['equity'],
        'cash' => c['cash'], 'cust' => customers(c), 'share' => l['share'] || 0.0,
        'nps' => l['nps'], 'churn' => l['churnRate'], 'rev' => l['rev'], 'op' => l['op'],
        'dead' => c['dead'], 'deadRound' => c['deadRound'], 'cause' => c['deathCause'],
        'series' => {
          'cash' => h.map { |x| x['cash'] }, 'op' => h.map { |x| x['op'] },
          'share' => h.map { |x| x['share'] }, 'rev' => h.map { |x| x['rev'] },
          'nps' => h.map { |x| x['nps'] }, 'churn' => h.map { |x| x['churnRate'] },
          'cust' => h.map { |x| x['cust'] }
        },
        'first' => f, 'last' => l, 'good' => good, 'bad' => bad, 'errs' => errs,
        'events' => ev_impact.first(6), 'strat' => strat, 'skills' => skills,
        'rec' => rec, 'goals' => goals,
        'leaderboard' => ranks.each_with_index.map do |x, i|
          prof = x['strat'] ? data['aiProfiles'].find { |p| p['s'] == x['strat'] } : nil
          { 'i' => i + 1, 'id' => x['id'], 'name' => x['name'], 'product' => x['product'], 'val' => valuation(g, x), 'human' => x['human'], 'dead' => x['dead'], 'color' => x['color'], 'who' => prof ? prof['who'] : 'Игрок' }
        end,
        'concl' => { 'ok' => ok_c, 'n' => c['rep']['conclusions'].length },
        'mgmt' => c['mgmt']
      }
    end

    def self.dimin(cur, eff)
      eff > 0 ? eff * clamp((100.0 - cur) / 55.0, 0.12, 1.2) : eff
    end

    def self.apply_card(c, card, eff)
      case card['m']
      when 'q' then c['q'] = clamp(c['q'] + dimin(c['q'], eff), 5.0, 100.0)
      when 'u' then c['u'] = clamp(c['u'] + dimin(c['u'], eff), 5.0, 100.0)
      when 'conv' then c['convP'] = clamp(c['convP'] + eff, -0.3, 0.5)
      when 'churn' then c['churnP'] = clamp(c['churnP'] + eff, -0.5, 0.45)
      when 'arpu' then c['arpuP'] = clamp(c['arpuP'] + eff, -0.3, 0.6)
      when 'cogs' then c['cogsP'] = clamp(c['cogsP'] + eff, -0.2, 0.4)
      when 'brand' then c['brand'] = clamp(c['brand'] + dimin(c['brand'], eff), 0.0, 100.0)
      when 'td' then c['td'] = clamp(c['td'] - eff, 0.0, 100.0)
      when 'fit' then c['fit'][card['seg']] = clamp(c['fit'][card['seg']] + eff, -1.0, 1.5)
      when 'capx' then c['capxP'] = clamp(c['capxP'] + eff, 0.0, 0.8)
      when 'reach' then c['reachP'] = clamp(c['reachP'] + eff, -0.2, 0.6)
      end
    end

    # ---------- безопасное представление для клиента ----------
    def self.sanitize_card(k)
      c2 = clone_obj(k)
      c2.delete('real')
      c2
    end

    def self.sanitize_for_client(g, viewer_company_id)
      viewer = by_id(g, viewer_company_id)
      ranks = rank_list(g)
      leader_val = ranks.empty? ? 0.0 : valuation(g, ranks[0])

      rivals_public = ranks.each_with_index.map do |c, idx|
        h_last = c['hist'][-1] || {}
        prof = c['strat'] ? data['aiProfiles'].find { |p| p['s'] == c['strat'] } : nil
        {
          'id' => c['id'],
          'slot' => c['slot'],
          'rank' => idx + 1,
          'name' => c['name'],
          'product' => c['product'],
          'color' => c['color'],
          'human' => c['human'],
          'who' => prof ? prof['who'] : 'Игрок',
          'dead' => c['dead'],
          'deadRound' => c['deadRound'],
          'price' => c['price'],
          'rating' => (c['q'] * 0.6 + c['u'] * 0.4).round,
          'val' => valuation(g, c).round,
          'gap' => (leader_val - valuation(g, c)).round,
          'share' => h_last['share'] || 0.0,
          'cust' => customers(c).round,
          'released' => (c['released'] || []).last(3).map { |r| { 'r' => r['r'], 't' => r['t'], 'bug' => r['bug'] } }
        }
      end

      me_view = nil
      if viewer
        me_view = clone_obj(viewer)
        me_view['backlog'] = me_view['backlog'].map { |k| sanitize_card(k) }
        me_view['active'] = me_view['active'].map do |a|
          a2 = a.dup
          a2['card'] = sanitize_card(a['card'])
          a2
        end
        me_view.delete('ai')
        me_view.delete('playerId')
        me_view['customersTotal'] = customers(viewer)
        me_view['customersBySeg'] = viewer['cohorts'].map { |co| sum(co) { |x| x['n'] } }
        me_view['valuation'] = valuation(g, viewer)
        me_view['debtTotal'] = debt(viewer)
        me_view['loanLimit'] = loan_limit(g, viewer)
        me_view['overdraftLimit'] = overdraft_limit(g, viewer)
        me_view['avgRev'] = avg_rev(viewer)
        me_view['npsCurrent'] = nps_of(g, viewer)
        me_view['rank'] = rank_of(g, viewer)
        me_view['roleCap'] = role_cap(g, viewer, me_view['dec'] && me_view['dec']['overtime'])
        me_view['voices'] = voices(g, viewer)
        if me_view['mini'] && me_view['mini']['type'] == 'ab'
          card_ab = find_card(viewer, me_view['mini']['card'])
          if card_ab
            h_ab = hash_f("#{g['seed']}:ab:#{card_ab['id']}")
            rel = card_ab['real'] / (card_ab['hi'].abs + card_ab['lo'].abs + 1e-9) * 2.0
            n_a = 400
            base_r = 0.08
            p_b = base_r * (1.0 + clamp(rel, -0.6, 1.2) * 0.25 + (h_ab - 0.5) * 0.08)
            c_a = (n_a * base_r * (0.92 + h_ab * 0.16)).round
            c_b = (n_a * p_b).round
            me_view['mini']['abPreview'] = { 'nA' => n_a, 'cA' => c_a, 'cB' => c_b, 'card' => sanitize_card(card_ab) }
          end
        end
        # добавляем текущие шумные метрики для дашборда
        if !viewer['hist'].empty?
          hl = viewer['hist'][-1]
          conv_raw = hl['reach'] > 0 ? hl['paid'] / hl['reach'] : 0.0
          me_view['noisyDash'] = {
            'churn' => noisy(g, viewer, 'churn', hl['churnRate'], 0.35),
            'nps' => noisy(g, viewer, 'nps', hl['nps'], 0.4),
            'share' => noisy(g, viewer, 'share', hl['share'], 0.3),
            'conv' => noisy(g, viewer, 'conv', conv_raw, 0.3),
            'reach' => noisy(g, viewer, 'f0', hl['reach'], 0.3),
            'interest' => noisy(g, viewer, 'f1', hl['interest'], 0.3)
          }
        end
      end

      res_view = nil
      if g['results']
        res_view = {
          'round' => g['results']['round'],
          'month' => g['results']['month'],
          'my' => viewer ? clone_obj(g['results']['per'][viewer['id']]) : nil,
          'bets' => viewer ? g['results']['bets'].select { |b| b['co'] == viewer['id'] } : [],
          'lines' => g['results']['lines'],
          'rank' => g['results']['rank'],
          'auctions' => g['results']['auctions'].map do |a|
            my_bid = viewer ? a['bids'].find { |b| b['id'] == viewer['id'] } : nil
            w_co = a['win'] ? by_id(g, a['win']) : nil
            {
              'slotName' => a['slot']['n'],
              'winId' => a['win'],
              'winName' => w_co ? w_co['name'] : nil,
              'winColor' => w_co ? w_co['color'] : nil,
              'price' => a['price'],
              'myBid' => my_bid ? my_bid['b'] : nil,
              'bidCount' => a['bids'].length
            }
          end
        }
        if res_view['my'] && res_view['my']['releases']
          res_view['my']['releases'] = res_view['my']['releases'].map do |rel_item|
            r2 = rel_item.dup
            r2['card'] = sanitize_card(r2['card']) if r2['card']
            r2
          end
        end
      end

      report_view = (g['finished'] && viewer) ? build_report(g, viewer) : nil
      if g['finished'] && !viewer
        # Если наблюдаем после финала, строим общий лидерборд
        report_view = build_report(g, g['companies'][0])
      end

      {
        'round' => g['round'],
        'totalRounds' => g['N'],
        'stage' => stage_of(g),
        'month' => month_of(g),
        'monthName' => MONTHS[month_of(g)],
        'nextMonthName' => MONTHS[month_of(g, g['round'] + 1)],
        'sprint' => sprint(g) > 1.0,
        'investRound' => invest_rounds(g).include?(g['round']),
        'finished' => g['finished'],
        'ind' => ind_of(g),
        'params' => params(g),
        'preset' => g['preset'],
        'diff' => g['diff'],
        'mentor' => g['mentor'],
        'goals' => g['goals'],
        'settings' => g['settings'],
        'market' => {
          'segs' => g['market']['segs'],
          'mods' => g['market']['mods'].select { |m| m['until'] >= g['round'] },
          'events' => g['market']['events'],
          'thisEvents' => g['thisEvents'] || [],
          'rumors' => (g['market']['rumors'] || []).map { |r| { 't' => r['t'] } }
        },
        'auctions' => (g['auctions'] || []).map { |sl| { 'id' => sl['id'], 'n' => sl['n'], 'd' => sl['d'], 'min' => sl['min'] } },
        'feed' => (g['feed'] || []).last(20),
        'rivals' => rivals_public,
        'me' => me_view,
        'results' => res_view,
        'report' => report_view
      }
    end
  end
end
