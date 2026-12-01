# frozen_string_literal: true

module ProductSim
  module AI
    E = Engine

    DIFF = {
      'easy' => { 'horizon' => 1, 'noise' => 0.35, 'mistake' => 0.25, 'tdWatch' => 75 },
      'medium' => { 'horizon' => 2, 'noise' => 0.18, 'mistake' => 0.1, 'tdWatch' => 60 },
      'hard' => { 'horizon' => 3, 'noise' => 0.07, 'mistake' => 0.03, 'tdWatch' => 48 }
    }.freeze

    W = {
      'price' => { 'cogs' => 2.0, 'conv' => 1.6, 'capx' => 1.5, 'u' => 1.0, 'q' => 0.8, 'churn' => 1.0, 'reach' => 1.2, 'arpu' => 0.5, 'brand' => 0.5, 'fit' => 1.0, 'td' => 1.0 },
      'premium' => { 'q' => 2.0, 'brand' => 1.8, 'u' => 1.3, 'arpu' => 1.6, 'churn' => 1.2, 'conv' => 0.8, 'fit' => 1.0, 'cogs' => 0.6, 'td' => 1.1, 'capx' => 0.7, 'reach' => 0.6 },
      'niche' => { 'fit' => 2.4, 'churn' => 1.5, 'q' => 1.2, 'u' => 1.1, 'conv' => 1.0, 'brand' => 0.9, 'arpu' => 1.0, 'td' => 1.0, 'cogs' => 0.8, 'capx' => 0.8, 'reach' => 0.8 },
      'growth' => { 'conv' => 2.0, 'reach' => 2.0, 'u' => 1.2, 'capx' => 1.2, 'q' => 0.9, 'brand' => 1.0, 'churn' => 1.0, 'arpu' => 0.8, 'fit' => 1.0, 'cogs' => 0.6, 'td' => 0.7 },
      'cautious' => { 'td' => 1.6, 'churn' => 1.6, 'cogs' => 1.5, 'q' => 1.1, 'u' => 1.0, 'arpu' => 1.2, 'conv' => 1.0, 'brand' => 0.7, 'fit' => 0.9, 'capx' => 1.0, 'reach' => 0.7 }
    }.freeze

    PRICE = {
      'price' => [0.75, 0.84, 0.93],
      'premium' => [1.05, 1.15, 1.28],
      'niche' => [0.95, 1.05, 1.15],
      'growth' => [0.85, 0.94, 1.03],
      'cautious' => [0.92, 1.0, 1.08]
    }.freeze

    ADS = {
      'price' => [0.12, 0.22, 0.35],
      'premium' => [0.1, 0.2, 0.32],
      'niche' => [0.1, 0.18, 0.28],
      'growth' => [0.25, 0.4, 0.6],
      'cautious' => [0.1, 0.17, 0.26]
    }.freeze

    MIX = {
      'price' => { 'social' => 0.6, 'search' => 0.4, 'pr' => 0.0, 'partners' => 0.1 },
      'premium' => { 'social' => 0.2, 'search' => 0.3, 'pr' => 0.5, 'partners' => 0.1 },
      'niche' => { 'social' => 0.3, 'search' => 0.3, 'pr' => 0.2, 'partners' => 0.3 },
      'growth' => { 'social' => 0.45, 'search' => 0.35, 'pr' => 0.1, 'partners' => 0.2 },
      'cautious' => { 'social' => 0.2, 'search' => 0.5, 'pr' => 0.3, 'partners' => 0.1 }
    }.freeze

    AGGR = { 'growth' => 0.85, 'price' => 0.55, 'premium' => 0.6, 'niche' => 0.45, 'cautious' => 0.3 }.freeze

    def self.df(g)
      DIFF[g['diff']] || DIFF['medium']
    end

    def self.noise(g, k = 1.0)
      1.0 + (E.rand_f(g) * 2.0 - 1.0) * df(g)['noise'] * k
    end

    def self.patterns(g)
      out = { 'priceCut' => [], 'adHeavy' => [], 'lowQ' => [] }
      g['companies'].each do |h|
        next if !h['human'] || h['dead'] || h['hist'].length < 2
        hist = h['hist']
        cuts = 0
        i = hist.length - 1
        while i > 0 && i > hist.length - 4
          cuts += 1 if hist[i]['price'] < hist[i - 1]['price'] * 0.98
          i -= 1
        end
        out['priceCut'] << h['id'] if cuts >= 2
        rivals = g['companies'].select { |x| x != h && !x['dead'] && !x['hist'].empty? }
        avg_reach = rivals.empty? ? 0.0 : E.sum(rivals) { |x| x['reachTot'] || 0.0 } / rivals.length.to_f
        out['adHeavy'] << h['id'] if (h['reachTot'] || 0.0) > avg_reach * 1.6 && hist.length >= 3
        rating = hist[-1]['q'] * 0.6 + hist[-1]['u'] * 0.4
        rp = hist[-2]['q'] * 0.6 + hist[-2]['u'] * 0.4
        out['lowQ'] << h['id'] if rating < 45 && rp < 45
      end
      out
    end

    def self.forecast(g, c, price, ads, horizon)
      p_info = E.params(g)
      segs = g['market']['segs']
      ind = E.ind_of(g)
      rivals = E.alive(g).reject { |x| x == c }
      cust = c['cohorts'].map { |co| E.sum(co) { |x| x['n'] } }
      cash = c['cash']
      op_sum = 0.0
      rev = 0.0
      cust_hist = []
      err = c['ai']['sizeErr'] || 1.0
      stage = E.stage_of(g)
      mix = channel_mix(g, c, ads)
      channels = E.data['channels']

      horizon.times do |t|
        r = g['round'] + t
        mon = E.month_of(g, r)
        season = ind['season'][mon]
        sp = E.sprint(g, r)
        new_t = 0.0
        rev = 0.0
        segs.each_with_index do |s, i|
          next if !c['segOpen'][i] || !s['open']
          tot = E.sum(E.alive(g)) { |x| E.customers(x, i) }
          in_m = [0.0, s['size'] * err - tot].max * p_info['inMarket'] * season * sp
          reach = 0.0
          channels.each_with_index do |ch, ci|
            next if ch['stage'] > stage
            w = E.sum(segs) { |q, _j| c['segOpen'][q['i']] ? q['aff'][ci] * q['size'] : 0.0 }
            reach += E.ch_reach(g, c, ch, mix[ch['id']]) * s['aff'][ci] * s['size'] / w if w > 0
          end
          aw = 1.0 - (1.0 - (1.0 - Math.exp(-reach / (s['size'] * 0.45)))) * (1.0 - c['brand'] / 260.0) * (1.0 - [0.3, cust[i] / s['size'].to_f * 2.5 * 0.7].min)
          my_u = E.utility(g, c, s, { 'price' => price * (c['tiers'] ? s['tier'] : 1.0) })['A']
          oth = 0.0
          rivals.each do |x|
            next unless x['segOpen'][i]
            l = x['hist'][-1] || {}
            rating = x['q'] * 0.6 + x['u'] * 0.4
            u = E.utility(g, x, s, { 'q' => rating, 'u' => rating })['A']
            awx = E.clamp(0.15 + (l['share'] || 0.15) * 1.8, 0.1, 0.9)
            oth += awx * u
          end
          share = my_u / (Math.exp(0.3) + my_u + oth)
          trial_r = p_info['trial'] * (0.6 + 0.8 * c['u'] / 100.0) * (1.0 + c['convP'])
          pay_r = p_info['pay'] * (0.6 + 0.8 * c['q'] / 100.0)
          nw = in_m * aw * share * trial_r * pay_r * c['ai']['bias']
          ch = p_info['churn'] * Math.exp(-(c['q'] - 50.0) / 60.0) * Math.exp(-(c['u'] - 50.0) / 80.0) * (1.0 - c['churnP'])
          cust[i] = cust[i] * (1.0 - ch) + nw
          new_t += nw
          pr = price * (c['tiers'] ? s['tier'] : 1.0) * (1.0 + c['arpuP'])
          if p_info['t'] == 'sub'
            rev += cust[i] * pr
          elsif p_info['t'] == 'inv'
            rev += (nw + cust[i] * p_info['repeat']) * pr
          else
            rev += (nw * p_info['freq'] * 0.5 + cust[i] * p_info['freq']) * pr
          end
        end
        tot_c = E.sum(cust)
        sal = E.sum(c['team']) { |m| m['sal'] } + E.cfg['rentBase'] + E.cfg['rentPerEmployee'] * c['team'].length
        var_cost = if p_info['t'] == 'sub'
                     tot_c * p_info['perUser'] + c['units'] * p_info['unit']['cost']
                   elsif p_info['t'] == 'inv'
                     rev * (p_info['unitCost'] / p_info['ref'].to_f) * (1.0 - c['cogsP']) + rev / p_info['ref'].to_f * p_info['perOrder']
                   else
                     c['units'] * p_info['unit']['cost'] + rev / p_info['ref'].to_f * p_info['perOrder']
                   end
        op = rev - sal - var_cost - ads - (p_info['license'] || 0.0)
        op_sum += op
        cash += op
        cust_hist << tot_c
        c['ai']['fNew'] = new_t if t == 0
      end
      { 'cash' => cash, 'cust' => E.sum(cust), 'segCust' => cust, 'op' => op_sum, 'rev' => rev, 'custHist' => cust_hist }
    end

    def self.gm_est(g)
      p_info = E.params(g)
      return 0.85 if p_info['t'] == 'sub'
      if p_info['t'] == 'inv'
        return [0.15, 1.0 - p_info['unitCost'] / p_info['ref'].to_f - p_info['perOrder'] / p_info['ref'].to_f - p_info['returns']].max
      end
      [0.15, 1.0 - (p_info['unit']['cost'] / p_info['unit']['per'].to_f + p_info['perOrder']) / p_info['ref'].to_f].max
    end

    def self.objective(g, c, f, price)
      p_info = E.params(g)
      arpu = price * (p_info['t'] == 'sub' ? 1.0 : (p_info['t'] == 'inv' ? p_info['repeat'] : p_info['freq'])) * (1.0 + c['arpuP'])
      churn = [0.03, p_info['churn'] * Math.exp(-(c['q'] - 50.0) / 45.0) * (1.0 - c['churnP'])].max
      clv = [arpu * gm_est(g) / churn, arpu * 18.0].min * 0.6
      lim = E.overdraft_limit(g, c)
      burn = E.sum(c['team']) { |m| m['sal'] } + E.cfg['rentBase']
      pen = f['cash'] < -lim * 0.3 ? -1e7 : (f['cash'] < 15000 ? -(15000 - f['cash']) * 3.0 : 0.0)
      foc = c['ai']['focus'] || 0
      case c['strat']
      when 'growth' then f['cust'] * clv * 1.5 + f['cash'] + pen
      when 'price' then f['cust'] * clv * 1.3 + f['cash'] + pen
      when 'premium' then f['cust'] * clv * 1.0 + f['cash'] + f['op'] * 0.3 + pen
      when 'niche' then f['segCust'][foc] * clv * 1.6 + (f['cust'] - f['segCust'][foc]) * clv * 0.7 + f['cash'] + pen
      else f['cust'] * clv * 0.85 + f['cash'] + (f['cash'] < burn * 4 ? -(burn * 4 - f['cash']) * 0.5 : 0.0) + pen * 1.5
      end
    end

    def self.channel_mix(g, c, total)
      st = E.stage_of(g)
      mix = MIX[c['strat']] || MIX['growth']
      ws = {}
      w0 = 0.0
      E.data['channels'].each_with_index do |ch, ci|
        w = ch['stage'] <= st ? mix[ch['id']] : 0.0
        w += 0.25 if c['ai']['shiftPR'] && (ch['id'] == 'pr' || ch['id'] == 'partners') && ch['stage'] <= st
        w *= 0.5 + g['market']['segs'][c['ai']['focus'] || 0]['aff'][ci] if c['strat'] == 'niche' && ch['stage'] <= st
        ws[ch['id']] = w
        w0 += w
      end
      out = {}
      E.data['channels'].each do |ch|
        out[ch['id']] = w0 > 0 ? (total * ws[ch['id']] / w0 / 100.0).round * 100 : 0
      end
      out
    end

    def self.score_fx(g, c, fx)
      return 0.0 unless fx
      s = 0.0
      w = W[c['strat']] || W['growth']
      fx.each do |k, v|
        if v.is_a?(Array) && v[0].is_a?(Numeric) && k != 'fit'
          eff = (v[0] - 1.0) * v[1]
          s += (%w[churn adcost cogs].include?(k) ? -eff : eff) * 6000.0
          next
        end
        case k
        when 'cash' then s += v * (c['strat'] == 'cautious' ? 1.4 : (c['strat'] == 'growth' ? 0.8 : 1.0))
        when 'q' then s += v * 700.0 * w['q']
        when 'u' then s += v * 600.0 * w['u']
        when 'brand' then s += v * 500.0 * w['brand']
        when 'td' then s -= v * 300.0 * w['td']
        when 'morale' then s += v * 250.0
        when 'moraleOne' then s += v * 60.0
        when 'mgmt' then s += v * 200.0
        when 'cust' then s += v * E.customers(c) * 60.0
        when 'quit' then s -= 4000.0
        when 'raise' then s -= v * 4000.0 * 6.0
        when 'churnP' then s += v * 60000.0
        when 'convP' then s += v * 50000.0
        when 'fit' then s += v[1] * 8000.0 * w['fit']
        when 'salAll' then s -= v * 20000.0 * 6.0
        end
      end
      s
    end

    def self.pick_option(g, c, item)
      best = 0
      bs = -1e18
      d = df(g)
      item['opts'].each_with_index do |o, i|
        s = score_fx(g, c, o['fx'])
        s += score_fx(g, c, o['later']['fx']) * 0.8 if o['later']
        s += score_fx(g, c, o['risk']['fx']) * o['risk']['p'] * (c['strat'] == 'cautious' ? 1.4 : (c['strat'] == 'growth' ? 0.7 : 1.0)) if o['risk']
        s *= noise(g)
        s += (E.rand_f(g) - 0.5) * 800.0
        if s > bs
          bs = s
          best = i
        end
      end
      best = (E.rand_f(g) * item['opts'].length).floor if E.rand_f(g) < d['mistake']
      best
    end

    def self.crisis_choice(c)
      { 'growth' => 3, 'price' => 2, 'premium' => 3, 'niche' => 1, 'cautious' => 0 }[c['strat']] || 2
    end

    def self.decide(g, c)
      p_info = E.params(g)
      d = c['dec']
      st = E.stage_of(g)
      dd = df(g)
      c['ai']['sizeErr'] ||= 1.0 + (E.rand_f(g) * 2.0 - 1.0) * dd['noise'] * 0.6
      c['ai']['focus'] ||= 0
      if c['strat'] == 'niche' && st >= 2 && !c['ai']['focusSet']
        c['ai']['focusSet'] = true
        best_s = 0
        bv = -1.0
        g['market']['segs'].first(3).each do |s|
          v = s['size'] * (s['q'] + s['b']) / (1.0 + s['p'])
          if v > bv
            bv = v
            best_s = s['i']
          end
        end
        c['ai']['focus'] = best_s
      end

      c['inbox'].each do |it|
        idx = it['kind'] == 'crisis' ? crisis_choice(c) : pick_option(g, c, it)
        E.choose(g, c, it, idx)
      end
      E.choose(g, c, c['caseItem'], pick_option(g, c, c['caseItem'])) if c['caseItem']
      play_mini(g, c) if c['mini']

      pat = patterns(g)
      c['ai']['react'] = nil
      rivals = E.alive(g).reject { |x| x == c }
      mkt_avg = rivals.empty? ? p_info['ref'] : E.sum(rivals) { |x| x['price'] } / rivals.length.to_f
      base = p_info['ref'] * 0.5 + mkt_avg * 0.5
      pm = PRICE[c['strat']].dup
      min_rival = (rivals.map { |x| x['price'] } + [p_info['ref']]).min
      unless pat['priceCut'].empty?
        if c['strat'] == 'price'
          pm << (min_rival / base * 0.95)
          c['ai']['react'] = 'priceWar'
        elsif c['strat'] == 'growth'
          pm << (min_rival / base)
        elsif c['strat'] == 'premium'
          c['ai']['react'] = 'quality'
        end
      end
      c['ai']['shiftPR'] = !pat['adHeavy'].empty? && c['strat'] != 'price'
      c['ai']['react'] = 'qualityMsg' if !pat['lowQ'].empty? && %w[premium niche].include?(c['strat'])

      rev_base = [E.avg_rev(c, 2), 4000.0].max
      budget_base = rev_base + [0.0, c['cash']].max / 10.0
      ads_cap = [5000.0, rev_base * (c['strat'] == 'growth' ? 0.9 : 0.6)].max
      max_sat_cap = E.sum(E.data['channels'].select { |ch| ch['stage'] <= st }) { |ch| ch['sat'] * 2.2 }
      ads_cap = [ads_cap, max_sat_cap].min
      ads_c = ADS[c['strat']].map { |x| [ads_cap, budget_base * x].min }
      ads_c = ads_c.map { |x| [x, [3000.0, E.avg_rev(c) * 0.4].max].min } if c['board'] > 0

      best = nil
      pm.each do |m|
        ads_c.each do |a|
          price = (base * m * 10.0).round / 10.0
          f = forecast(g, c, price, a, dd['horizon'])
          sc = objective(g, c, f, price) * noise(g, 0.5)
          best = { 'sc' => sc, 'price' => price, 'ads' => a, 'f' => f } if best.nil? || sc > best['sc']
        end
      end
      if E.rand_f(g) < dd['mistake']
        best['price'] = (base * pm[(E.rand_f(g) * pm.length).floor] * 10.0).round / 10.0
        best['ads'] = ads_c[(E.rand_f(g) * ads_c.length).floor]
      end

      max_up = c['price'] * 1.12
      d['price'] = [0.5, [best['price'], max_up].min].max
      c['ai']['lastF'] = forecast(g, c, d['price'], best['ads'], 1)
      c['ai']['fNew0'] = c['ai']['fNew']
      d['ch'] = channel_mix(g, c, best['ads'])
      d['discount'] = (%w[price growth].include?(c['strat']) && st >= 3 && E.rand_f(g) < 0.15) ? 0.1 : 0.0
      d['tiers'] = st >= 3 && p_info['t'] == 'sub' && %w[premium growth cautious].include?(c['strat']) && g['market']['segs'].any? { |s| s['tier'] > 1 && c['segOpen'][s['i']] }

      plan_capacity(g, c, d, best['f'])
      plan_team(g, c, d)
      plan_roadmap(g, c, d)

      if st >= 2 && E.rand_f(g) < (%w[cautious niche].include?(c['strat']) ? 0.2 : 0.1) && c['cash'] > 40000
        rt = E.rand_f(g) < 0.5 ? 'comp' : 'survey'
        test = d.merge('research' => (d['research'] || []) + [{ 'type' => rt }])
        d['research'] = test['research'] if E.plan_check(g, c, test)['ok']
      end

      burn = E.sum(c['team']) { |m| m['sal'] } + d['ch'].values.inject(0.0, :+)
      if %w[growth price].include?(c['strat']) && c['cash'] < burn * 2 && E.loan_limit(g, c) > 10000 && c['crisis'] == 0
        d['loan'] = [E.loan_limit(g, c), ((burn * 2 / 1000.0).round * 1000)].min
      end
      if c['strat'] == 'cautious' && E.debt(c) > 0 && c['cash'] > 120000
        d['repay'] = ([E.debt(c), c['cash'] - 90000].min / 1000.0).round * 1000
      end
      if st >= 3 && !c['segOpen'][3] && ((c['strat'] == 'growth' && c['cash'] > 70000) || (c['strat'] == 'premium' && c['cash'] > 90000 && c['fit'][3] > 0.1) || (c['strat'] == 'niche' && c['cash'] > 80000 && E.rand_f(g) < 0.3))
        d['enter'] = true
      end
      if c['bet']
        thr = { 'growth' => 0.4, 'price' => 0.5, 'premium' => 0.5, 'niche' => 0.55, 'cautious' => 0.65 }[c['strat']]
        d['bet'] = c['bet']['p'] >= thr && c['cash'] > c['bet']['cost'] * (c['strat'] == 'cautious' ? 5 : 3)
      end

      d['bids'] = {}
      spend = E.spend_of(g, c, d)['total']
      free = [0.0, c['cash'] + (d['loan'] || 0) - spend].max
      arpu = (!c['hist'].empty? ? c['hist'][-1]['arpu'] : c['price']) || c['price']
      g['auctions'].each do |sl|
        v = 0.0
        v = sl['val'] * 0.004 * arpu * 6.0 * (c['strat'] == 'growth' ? 1.3 : 1.0) if sl['id'] == 'ad'
        v = [50.0, (c['ai']['fNew'] || 50.0)].max * 0.12 * 3.0 * arpu * 4.0 if sl['id'] == 'partner'
        v = sl['val'] * 0.8 if sl['id'] == 'tender'
        v = sl['lot']['n'] * 0.6 * arpu * 4.0 if sl['lot'] && sl['lot']['kind'] == 'clients'
        v = c['team'].length < E.cfg['maxTeam'] - 1 ? 6000.0 : 0.0 if sl['lot'] && sl['lot']['kind'] == 'team'
        v *= 1.3 if sl['id'] == 'ad' && !pat['adHeavy'].empty?
        bid = (v * AGGR[c['strat']] * (0.6 + E.rand_f(g) * 0.5) / 100.0).round * 100
        if bid >= sl['min'] && bid * 4 < free
          d['bids'][sl['id']] = bid
          free -= bid
        end
      end

      guard = 0
      while !E.budget_check(g, c, d)['ok'] && guard < 8
        guard += 1
        E.data['channels'].each { |ch| d['ch'][ch['id']] = ((d['ch'][ch['id']] || 0) * 0.6 / 100.0).round * 100 }
        d['bids'] = {}
        d['bet'] = false
        d['enter'] = false
        d['research'] = []
        d['hire'] = []
        if p_info['t'] == 'inv'
          d['buy'] = (d['buy'] * 0.7).round
        elsif d['units'] > 0
          d['units'] = [0, d['units'] - 1].max
        end
      end

      d['confirmed'] = { 'roadmap' => true, 'budget' => true }
      g['feed'] << { 'r' => g['round'], 'kind' => 'react', 'co' => c['id'], 't' => "#{c['name']} отвечает на снижение цен соперника" } if c['ai']['react'] == 'priceWar'
    end

    def self.plan_capacity(g, c, d, _f)
      p_info = E.params(g)
      ind = E.ind_of(g)
      capx = 1.0 + c['capxP']
      ln = c['lastNums']
      l = c['hist'][-1]
      s_now = ind['season'][E.month_of(g, g['round'])]
      grow = c['strat'] == 'growth' ? 1.12 : (c['strat'] == 'cautious' ? 1.02 : 1.07)

      if p_info['t'] == 'sub'
        new_f = [c['ai']['fNew'] || 0.0, l ? l['paid'] : 50.0].max * noise(g, 0.5)
        need = ((E.customers(c) + new_f * 1.2) / (p_info['unit']['per'] * capx)).ceil + (c['strat'] == 'cautious' ? 0 : 1)
        d['units'] = need - c['units']
        d['units'] = d['units'] < -1 ? d['units'] + 1 : 0 if d['units'] < 0
        return
      end

      base = (ln && ln['orders'] && ln['orders'] > 0) ? ln['orders'] : (p_info['t'] == 'inv' ? E.customers(c) * p_info['repeat'] + 60 : E.customers(c) * p_info['freq'] + 60)
      s_last = ind['season'][E.month_of(g, g['round'] - 1)] || s_now
      dem = lambda do |r|
        s_r = ind['season'][E.month_of(g, r)]
        base * (grow**(r - g['round'] + 1)) * Math.sqrt(s_r / s_last.to_f) * noise(g, 0.4)
      end

      if p_info['t'] == 'inv'
        lq = [1, p_info['lead'] || 1].max
        proj = c['stock']
        (g['round']...(g['round'] + lq)).each do |r|
          proj += E.sum(c['pipe'].select { |p| p['kind'] == 'stock' && p['arrive'] == r }) { |p| p['units'] }
          proj = [0.0, proj - dem.call(r)].max
        end
        proj += E.sum(c['pipe'].select { |p| p['kind'] == 'stock' && p['arrive'] == g['round'] + lq }) { |p| p['units'] }
        safety = c['strat'] == 'cautious' ? 1.05 : 1.2
        d['buy'] = [0, ((dem.call(g['round'] + lq) * safety - proj) / 10.0).round * 10].max
      else
        nxt = dem.call(g['round'] + 1) * 1.08
        pipe_u = E.sum(c['pipe'].select { |p| p['kind'] == 'units' }) { |p| p['units'] }
        need_u = (nxt / (p_info['unit']['per'] * capx)).ceil
        delta = need_u - c['units'] - pipe_u.to_i
        d['units'] = delta > 0 ? delta : (delta < -1 ? delta + 1 : 0)
      end
    end

    def self.plan_team(g, c, d)
      st = E.stage_of(g)
      d['hire'] = []
      d['fire'] = []
      return if st < 2
      burn = E.sum(c['team']) { |m| m['sal'] }
      runway = c['cash'] / [1.0, burn + 3000 - E.avg_rev(c, 2) * 0.5].max
      sup_cap = E.cfg['founderSupport'] + c['team'].count { |m| m['role'] == 'sup' } * E.cfg['supportPerPerson']
      d['hire'] << 'sup' if c['team'].length < E.cfg['maxTeam'] && E.customers(c) > sup_cap * 0.9 && runway > 4
      if c['team'].length + d['hire'].length < E.cfg['maxTeam'] && runway > (c['strat'] == 'cautious' ? 10 : (c['strat'] == 'growth' ? 4 : 6)) && E.rand_f(g) < 0.5
        need = { 'dev' => 0.0, 'des' => 0.0, 'mkt' => 0.0, 'an' => 0.0 }
        c['backlog'].each { |k| k['r'].each { |r, val| need[r] += val if need.key?(r) } }
        cap = E.role_cap(g, c, false)
        worst = 'dev'
        wr = 0.0
        need.each do |r2, val|
          ratio = val / [1.0, cap[r2]].max
          if ratio > wr
            wr = ratio
            worst = r2
          end
        end
        d['hire'] << worst
      end
      if runway < 2 && c['cash'] < 20000 && c['team'].length > 4 && c['strat'] != 'growth'
        m = c['team'].reject { |x| x['role'] == 'dev' }.min_by { |a| a['skill'] }
        d['fire'] << m['id'] if m
      end
    end

    def self.plan_roadmap(g, c, d)
      w = W[c['strat']] || W['growth']
      dd = df(g)
      st = E.stage_of(g)
      d['plan'] = []
      d['overtime'] = false
      cards = c['backlog'].map do |k|
        mid = (k['lo'] + k['hi']) / 2.0 * (0.5 + k['conf'] / 200.0)
        v = mid / (E::SPAN[k['m']] || 1.0) * (w[k['m']] || 1.0)
        if k['m'] == 'fit'
          v *= 0.1 if !c['segOpen'][k['seg']] && !(k['seg'] == 3 && st >= 3)
          v *= 2.0 if c['strat'] == 'niche' && k['seg'] == c['ai']['focus']
        end
        v *= (c['td'] > dd['tdWatch'] ? 3.0 : (c['td'] > 35 ? 1.2 : 0.3)) if k['m'] == 'td'
        v *= 0.2 if k['m'] == 'capx' && E.params(g)['t'] == 'inv'
        v *= 1.5 if c['ai']['react'] == 'quality' && %w[q brand].include?(k['m'])
        v *= noise(g, 0.8)
        { 'k' => k, 'v' => v / k['cost'].to_f }
      end.sort_by { |x| -x['v'] }

      cards.each do |x|
        fast = c['strat'] == 'growth' && c['td'] < 45 && x['k']['dur'] == 1 && E.rand_f(g) < 0.35
        trial = d['plan'] + [{ 'id' => x['k']['id'], 'fast' => fast }]
        d['plan'] = trial if E.plan_check(g, c, d.merge('plan' => trial))['ok']
      end

      if c['strat'] == 'growth' && c['otStreak'] < 1 && E.rand_f(g) < 0.25
        extra = cards.find { |x| !d['plan'].any? { |p| p['id'] == x['k']['id'] } }
        if extra
          test = d.merge('overtime' => true, 'plan' => d['plan'] + [{ 'id' => extra['k']['id'], 'fast' => false }])
          if E.plan_check(g, c, test)['ok']
            d['overtime'] = true
            d['plan'] = test['plan']
          end
        end
      end
    end

    def self.play_mini(g, c)
      m = c['mini']
      dd = df(g)
      case m['type']
      when 'pitch'
        ms = E.pitch_metrics(g, c)
        liked = ms.select { |x| m['investor']['likes'].include?(x['id']) }.map { |x| x['id'] }
        others = ms.select { |x| !liked.include?(x['id']) && x['good'] }.map { |x| x['id'] }
        picks = (liked + others).first(3)
        picks = E.shuffle(g, ms.map { |x| x['id'] }).first(3) if E.rand_f(g) < dd['mistake'] * 2
        E.mini_result(g, c, { 'picks' => picks, 'arg' => (E.rand_f(g) < 1.0 - dd['mistake'] ? m['investor']['prof'] : 'growth') })
        burn_m = E.sum(c['team']) { |x| x['sal'] } + E.cfg['rentBase']
        want = %w[growth price].include?(c['strat']) || (c['strat'] != 'cautious' && c['cash'] < burn_m * 6) || (c['strat'] == 'cautious' && c['cash'] < burn_m * 4)
        E.accept_pitch(g, c, want && m['offer'] && m['offer']['amount'] > 0)
        c['ai']['pitched'] = true if m['offer'] && m['offer']['amount'] > 0
      when 'ab' then E.mini_result(g, c, { 'acc' => 0.5 + E.rand_f(g) * 0.4 })
      when 'prio' then E.mini_result(g, c, { 'score' => 0.5 + E.rand_f(g) * 0.4 })
      when 'crisis'
        choices = m['steps'].map { |s| (!s['best'].nil? && E.rand_f(g) > dd['mistake']) ? s['best'] : s['def'] }
        E.mini_result(g, c, { 'choices' => choices })
      else
        E.mini_result(g, c, { 'skip' => true })
      end
    end

    def self.learn(_g, c)
      h = c['hist'][-1]
      return if h.nil? || c['ai']['fNew0'].nil? || c['ai']['fNew0'] == 0
      ratio = E.clamp(h['new'] / [1.0, c['ai']['fNew0'] / c['ai']['bias']].max, 0.3, 3.0)
      c['ai']['bias'] = E.clamp(c['ai']['bias'] * 0.6 + ratio * 0.4, 0.3, 3.0)
    end

    def self.prof(c)
      E.data['aiProfiles'].find { |p| p['s'] == c['strat'] }
    end

    def self.lines(g, res, start)
      out = []
      used = {}
      say = lambda do |c, kind|
        return if used[c['id']] || out.length >= 3
        p = prof(c)
        return unless p
        l_arr = p['lines'][kind]
        return unless l_arr && !l_arr.empty?
        used[c['id']] = true
        out << { 'co' => c['id'], 't' => l_arr[(E.rand_f(g) * l_arr.length).floor], 'kind' => kind, 'who' => p['voice'] }
      end

      humans = g['companies'].select { |c| c['human'] }
      res['auctions'].each do |a|
        next if a['win'].nil? || a['bids'].length < 2
        w = E.by_id(g, a['win'])
        human_lost = a['bids'].any? { |b| x = E.by_id(g, b['id']); x && x['human'] && b['id'] != a['win'] }
        say.call(w, 'win') if w && !w['human'] && human_lost
        if w && w['human']
          a['bids'].each do |b|
            x = E.by_id(g, b['id'])
            say.call(x, 'lose') if x && !x['human'] && b['id'] != a['win']
          end
        end
      end

      humans.each do |h|
        next if h['dead']
        hist = h['hist']
        next if hist.length < 2
        if hist[-1]['price'] < hist[-2]['price'] * 0.9
          t = E.alive(g).select { |c| %w[premium price].include?(c['strat']) }
          say.call(E.pick(g, t), 'tease') unless t.empty?
        end
        r_now = E.rank_of(g, h)
        r_prev = start[h['id']] ? start[h['id']]['rank'] : r_now
        if r_now < r_prev
          passed = E.rank_list(g)[r_now]
          say.call(passed, 'respect') if passed && !passed['human'] && !passed['dead']
        end
        if h['rels'] && h['rels'].any? { |r| !r['delayed'] && !r['bug'] && r['eff'] > 0 && r['card']['cost'] >= 8 }
          any_ai = E.alive(g).reject { |c| c['human'] }
          say.call(E.pick(g, any_ai), 'respect') if !any_ai.empty? && E.rand_f(g) < 0.5
        end
      end
      out
    end
  end
end
