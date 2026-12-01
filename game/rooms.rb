# frozen_string_literal: true

require 'json'
require 'securerandom'
require 'thread'
require 'fileutils'
require_relative 'engine'
require_relative 'ai'

module ProductSim
  class RoomManager
    CODE_CHARS = %w[A B C D E F G H J K M N P Q R S T U V W X Y Z 2 3 4 5 6 7 8 9].freeze
    MAX_ROOM_AGE_SEC = 24 * 3600

    def initialize(snapshot_path = nil)
      @rooms = {}
      @mutex = Mutex.new
      @snapshot_path = snapshot_path
      load_snapshot if @snapshot_path && File.exist?(@snapshot_path)
    end

    def create_room(opts = {})
      @mutex.synchronize do
        cleanup_expired_locked
        code = generate_code_locked
        solo = !!opts['solo']
        max_players = solo ? 1 : Engine.clamp((opts['maxPlayers'] || 4).to_i, 2, 8)
        preset_id = opts['presetId'] || 'p20'
        ind_id = opts['industryId'] || 'random'
        diff = opts['difficulty'] || 'medium'
        timers = opts['timers'] == true
        round_seconds = Engine.clamp((opts['roundSeconds'] || 90).to_i, 30, 300)
        fill_ai = opts.key?('fillAi') ? !!opts['fillAi'] : true
        scenario = opts['scenario']
        mentor = opts['mentor'] || 'anna'
        goals = opts['goals'].is_a?(Array) ? opts['goals'] : []

        host_token = SecureRandom.hex(16)
        room = {
          'code' => code,
          'status' => 'lobby',
          'solo' => solo,
          'version' => 1,
          'createdAt' => Time.now.to_i,
          'updatedAt' => Time.now.to_i,
          'hostToken' => host_token,
          'settings' => {
            'industryId' => ind_id,
            'presetId' => preset_id,
            'difficulty' => diff,
            'maxPlayers' => max_players,
            'fillAi' => fill_ai,
            'timers' => timers,
            'roundSeconds' => round_seconds,
            'scenario' => scenario,
            'mentor' => mentor,
            'goals' => goals
          },
          'slots' => (1..max_players).map do |n|
            {
              'slot' => n,
              'occupied' => false,
              'name' => nil,
              'product' => nil,
              'playerToken' => nil,
              'lastSeen' => nil
            }
          end,
          'game' => nil,
          'phaseMode' => 'plan',
          'submitted' => {},
          'retroReady' => {},
          'phaseDeadline' => nil
        }

        if solo
          p_token = SecureRandom.hex(16)
          p_name = clean_str(opts['playerName'], 24) || random_company_name
          p_prod = clean_str(opts['productName'], 24) || random_product_name
          room['slots'][0].merge!(
            'occupied' => true,
            'name' => p_name,
            'product' => p_prod,
            'playerToken' => p_token,
            'lastSeen' => Time.now.to_i
          )
          start_game_locked(room)
          @rooms[code] = room
          save_snapshot_locked
          return {
            'ok' => true,
            'code' => code,
            'solo' => true,
            'slot' => 1,
            'playerToken' => p_token,
            'hostToken' => host_token
          }
        end

        @rooms[code] = room
        save_snapshot_locked
        {
          'ok' => true,
          'code' => code,
          'solo' => false,
          'hostToken' => host_token
        }
      end
    end

    def join_slot(code, opts = {})
      @mutex.synchronize do
        room = find_room_locked(code)
        return { 'ok' => false, 'error' => 'Комната не найдена' } unless room

        existing_token = opts['playerToken']
        if existing_token
          mine = room['slots'].find { |s| s['occupied'] && s['playerToken'] == existing_token }
          if mine
            # Разрешаем переименовать в лобби или просто вернуться на своё место
            if room['status'] == 'lobby' && (opts['slot'].nil? || opts['slot'].to_i == mine['slot'])
              mine['name'] = clean_str(opts['name'], 24) || mine['name']
              mine['product'] = clean_str(opts['product'], 24) || mine['product']
              mine['lastSeen'] = Time.now.to_i
              bump_locked(room)
              return { 'ok' => true, 'code' => room['code'], 'slot' => mine['slot'], 'playerToken' => existing_token }
            elsif room['status'] != 'lobby'
              mine['lastSeen'] = Time.now.to_i
              return { 'ok' => true, 'code' => room['code'], 'slot' => mine['slot'], 'playerToken' => existing_token }
            end
          end
        end

        return { 'ok' => false, 'error' => 'Игра уже началась — новые места закрыты' } if room['status'] != 'lobby'

        slot_num = opts['slot'].to_i
        slot_obj = room['slots'].find { |s| s['slot'] == slot_num }
        return { 'ok' => false, 'error' => 'Такого номера игрока нет' } unless slot_obj
        if slot_obj['occupied'] && slot_obj['playerToken'] != existing_token
          return { 'ok' => false, 'error' => "Игрок №#{slot_num} уже занят. Выберите другой номер!" }
        end

        # Если игрок переключается на другой слот в лобби, освобождаем старый
        if existing_token
          prev = room['slots'].find { |s| s['occupied'] && s['playerToken'] == existing_token }
          if prev && prev != slot_obj
            prev.merge!('occupied' => false, 'name' => nil, 'product' => nil, 'playerToken' => nil)
          end
        end

        p_token = (existing_token && !existing_token.empty?) ? existing_token : SecureRandom.hex(16)
        slot_obj.merge!(
          'occupied' => true,
          'name' => clean_str(opts['name'], 24) || "Команда #{slot_num}",
          'product' => clean_str(opts['product'], 24) || random_product_name,
          'playerToken' => p_token,
          'lastSeen' => Time.now.to_i
        )
        bump_locked(room)
        save_snapshot_locked
        { 'ok' => true, 'code' => room['code'], 'slot' => slot_num, 'playerToken' => p_token }
      end
    end

    def leave_slot(code, player_token)
      @mutex.synchronize do
        room = find_room_locked(code)
        return { 'ok' => false, 'error' => 'Комната не найдена' } unless room
        return { 'ok' => false, 'error' => 'Нельзя выйти после старта' } if room['status'] != 'lobby'

        slot_obj = room['slots'].find { |s| s['occupied'] && s['playerToken'] == player_token }
        return { 'ok' => false, 'error' => 'Слот не найден' } unless slot_obj

        slot_obj.merge!('occupied' => false, 'name' => nil, 'product' => nil, 'playerToken' => nil)
        bump_locked(room)
        save_snapshot_locked
        { 'ok' => true }
      end
    end

    def update_settings(code, host_token, patch)
      @mutex.synchronize do
        room = find_room_locked(code)
        return { 'ok' => false, 'error' => 'Комната не найдена' } unless room
        return { 'ok' => false, 'error' => 'Настройки меняет создатель комнаты' } unless host?(room, host_token)
        return { 'ok' => false, 'error' => 'Игра уже запущена' } if room['status'] != 'lobby'

        st = room['settings']
        st['industryId'] = patch['industryId'] if patch.key?('industryId')
        st['presetId'] = patch['presetId'] if patch.key?('presetId')
        st['difficulty'] = patch['difficulty'] if patch.key?('difficulty')
        st['fillAi'] = !!patch['fillAi'] if patch.key?('fillAi')
        st['timers'] = !!patch['timers'] if patch.key?('timers')
        st['roundSeconds'] = Engine.clamp(patch['roundSeconds'].to_i, 30, 300) if patch.key?('roundSeconds')
        if patch.key?('maxPlayers')
          new_max = Engine.clamp(patch['maxPlayers'].to_i, 2, 8)
          cur_max = room['slots'].length
          if new_max > cur_max
            ((cur_max + 1)..new_max).each do |n|
              room['slots'] << { 'slot' => n, 'occupied' => false, 'name' => nil, 'product' => nil, 'playerToken' => nil, 'lastSeen' => nil }
            end
          elsif new_max < cur_max
            can_shrink = room['slots'][new_max..-1].none? { |s| s['occupied'] }
            return { 'ok' => false, 'error' => 'Сначала освободите верхние номера игроков' } unless can_shrink
            room['slots'] = room['slots'].first(new_max)
          end
          st['maxPlayers'] = new_max
        end
        bump_locked(room)
        save_snapshot_locked
        { 'ok' => true }
      end
    end

    def start_game(code, auth_token)
      @mutex.synchronize do
        room = find_room_locked(code)
        return { 'ok' => false, 'error' => 'Комната не найдена' } unless room
        return { 'ok' => false, 'error' => 'Игра уже идёт' } if room['status'] != 'lobby'
        unless host_or_slot1?(room, auth_token)
          return { 'ok' => false, 'error' => 'Запустить игру может создатель комнаты или Игрок №1' }
        end

        occupied = room['slots'].select { |s| s['occupied'] }
        return { 'ok' => false, 'error' => 'Хотя бы один игрок должен выбрать номер' } if occupied.empty?

        start_game_locked(room)
        save_snapshot_locked
        { 'ok' => true }
      end
    end

    def get_state(code, player_token = nil, host_token = nil)
      @mutex.synchronize do
        room = find_room_locked(code)
        return nil unless room
        check_timer_locked(room)
        build_client_payload_locked(room, player_token, host_token)
      end
    end

    def room_version(code)
      @mutex.synchronize do
        room = find_room_locked(code)
        return nil unless room
        check_timer_locked(room)
        room['version']
      end
    end

    def handle_action(code, player_token, host_token, body)
      @mutex.synchronize do
        room = find_room_locked(code)
        return { 'ok' => false, 'error' => 'Комната не найдена' } unless room
        check_timer_locked(room)
        return { 'ok' => false, 'error' => 'Игра ещё не началась' } unless room['game']

        g = room['game']
        c = find_company_by_token(room, player_token)
        action = body['type'].to_s

        if action == 'force_advance'
          return { 'ok' => false, 'error' => 'Только создатель комнаты может двигать раунд' } unless host_or_slot1?(room, host_token || player_token)
          force_advance_locked(room)
          save_snapshot_locked
          return { 'ok' => true, 'state' => build_client_payload_locked(room, player_token, host_token) }
        end

        if action == 'spectate_step'
          return { 'ok' => false, 'error' => 'Нет прав' } unless c || host_or_slot1?(room, host_token || player_token)
          return { 'ok' => false, 'error' => 'Есть ещё живые игроки' } unless Engine.humans_alive(g).empty?
          loop do
            Engine.resolve_round(g)
            Engine.next_round(g)
            break if !body['all'] || g['finished']
          end
          room['status'] = 'finished' if g['finished']
          room['phaseMode'] = g['finished'] ? 'finished' : 'plan'
          bump_locked(room)
          save_snapshot_locked
          return { 'ok' => true, 'state' => build_client_payload_locked(room, player_token, host_token) }
        end

        return { 'ok' => false, 'error' => 'Вы не являетесь участником этой партии' } unless c
        update_last_seen_locked(room, player_token)

        case action
        when 'choose_inbox'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          it = c['inbox'].find { |x| x['id'] == body['itemId'] }
          return { 'ok' => false, 'error' => 'Письмо не найдено' } unless it
          res = Engine.choose(g, c, it, body['optionIndex'].to_i)
          return { 'ok' => false, 'error' => 'Вариант недоступен' } if res.nil?
          bump_locked(room)
          save_snapshot_locked

        when 'choose_case'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          return { 'ok' => false, 'error' => 'Кейс не найден' } unless c['caseItem']
          res = Engine.choose(g, c, c['caseItem'], body['optionIndex'].to_i)
          return { 'ok' => false, 'error' => 'Вариант недоступен' } if res.nil?
          bump_locked(room)
          save_snapshot_locked

        when 'mini_submit'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          return { 'ok' => false, 'error' => 'Мини-игра не найдена' } unless c['mini']
          res = Engine.mini_result(g, c, body['payload'] || {})
          return { 'ok' => false, 'error' => 'Мини-игра уже завершена' } if res.nil?
          bump_locked(room)
          save_snapshot_locked

        when 'mini_accept_pitch'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          Engine.accept_pitch(g, c, !!body['accept'])
          bump_locked(room)
          save_snapshot_locked

        when 'start_interview'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          if c['mini'] && !c['mini']['done'] && c['mini']['type'] != 'interview'
            return { 'ok' => false, 'error' => 'В этом месяце уже есть другая мини-игра' }
          end
          seg = (body['seg'] || 0).to_i
          dec = c['dec'] || Engine.default_decision(g, c)
          res_list = (dec['research'] || []).reject { |r| r['type'] == 'interview' }
          if body['cancel']
            dec['research'] = res_list
            c['mini'] = nil if c['mini'] && c['mini']['type'] == 'interview' && !c['mini']['done']
          else
            trial_dec = dec.merge('research' => res_list + [{ 'type' => 'interview', 'seg' => seg }])
            pc = Engine.plan_check(g, c, trial_dec)
            return { 'ok' => false, 'error' => "Не хватает сил команды: #{pc['errs'].first}" } unless pc['ok']
            dec['research'] = trial_dec['research']
            c['mini'] = { 'type' => 'interview', 'seg' => seg, 'done' => false }
          end
          c['dec'] = dec
          bump_locked(room)
          save_snapshot_locked

        when 'cancel_active_card'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          a = c['active'].find { |x| x['card']['id'] == body['cardId'] }
          return { 'ok' => false, 'error' => 'Задача в работе не найдена' } unless a
          c['active'].delete(a)
          a['card']['born'] = g['round']
          c['backlog'] << a['card']
          bump_locked(room)
          save_snapshot_locked

        when 'update_draft'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          return { 'ok' => false, 'error' => 'Ход уже отправлен' } if room['submitted'][c['id']]
          apply_decision_patch(g, c, body['dec'] || {})
          c['hyp'] = find_hyp(body['hyp']) if body.key?('hyp')
          bump_locked(room)
          save_snapshot_locked

        when 'submit_turn'
          return { 'ok' => false, 'error' => 'Сейчас этап итогов месяца' } unless room['phaseMode'] == 'plan'
          return { 'ok' => false, 'error' => 'Вы уже завершили ход, ждём остальных' } if room['submitted'][c['id']]
          return { 'ok' => false, 'error' => 'Компания обанкротилась' } if c['dead']

          apply_decision_patch(g, c, body['dec']) if body['dec'].is_a?(Hash)
          c['hyp'] = find_hyp(body['hyp']) if body.key?('hyp')

          unanswered = c['inbox'].any? { |it| it['req'] && !it['done'] }
          return { 'ok' => false, 'error' => 'Сначала ответьте на вопросы во вкладке «Новости»', 'goto' => 'news' } if unanswered

          pc = Engine.plan_check(g, c, c['dec'])
          return { 'ok' => false, 'error' => "Перегруз команды: #{pc['errs'].first}", 'goto' => 'product' } unless pc['ok']

          bc = Engine.budget_check(g, c, c['dec'])
          return { 'ok' => false, 'error' => "Проблема с бюджетом: #{bc['errs'].first}", 'goto' => 'market' } unless bc['ok']

          if (c['caseItem'] && !c['caseItem']['done']) || (c['mini'] && (!c['mini']['done'] || c['mini']['awaitAccept']))
            return { 'ok' => false, 'error' => 'Осталось решить ситуацию месяца!', 'goto' => 'case' }
          end

          c['hyp']['r'] = g['round'] if c['hyp'] && !c['hyp']['r']
          room['submitted'][c['id']] = true
          maybe_resolve_round_locked(room)
          save_snapshot_locked

        when 'choose_conclusion'
          return { 'ok' => false, 'error' => 'Итоги ещё не рассчитаны' } unless room['phaseMode'] == 'retro'
          o = Engine.choose_conclusion(g, c, body['index'].to_i)
          return { 'ok' => false, 'error' => 'Вывод уже выбран' } unless o
          bump_locked(room)
          save_snapshot_locked

        when 'next_round'
          return { 'ok' => false, 'error' => 'Сейчас не этап итогов' } unless room['phaseMode'] == 'retro'
          room['retroReady'][c['id']] = true
          maybe_advance_round_locked(room)
          save_snapshot_locked

        else
          return { 'ok' => false, 'error' => 'Неизвестное действие' }
        end

        { 'ok' => true, 'state' => build_client_payload_locked(room, player_token, host_token) }
      end
    end

    private

    def start_game_locked(room)
      st = room['settings']
      occupied = room['slots'].select { |s| s['occupied'] }.sort_by { |s| s['slot'] }
      players = occupied.map do |s|
        {
          'slot' => s['slot'],
          'name' => s['name'],
          'product' => s['product'],
          'playerId' => s['playerToken']
        }
      end
      ai_count = if room['solo']
                   5
                 elsif st['fillAi']
                   [0, 6 - players.length].max
                 else
                   0
                 end
      room['game'] = Engine.new_game(
        'mode' => room['solo'] ? 'solo' : 'online',
        'industryId' => st['industryId'],
        'presetId' => st['presetId'],
        'difficulty' => st['difficulty'],
        'players' => players,
        'aiCount' => ai_count,
        'timers' => st['timers'],
        'roundSeconds' => st['roundSeconds'],
        'scenario' => st['scenario'],
        'mentor' => st['mentor'],
        'goals' => st['goals']
      )
      room['status'] = 'playing'
      room['phaseMode'] = 'plan'
      room['submitted'] = {}
      room['retroReady'] = {}
      set_deadline_locked(room)
      bump_locked(room)
    end

    def set_deadline_locked(room)
      st = room['settings']
      if st['timers'] && room['status'] == 'playing'
        sec = room['phaseMode'] == 'plan' ? st['roundSeconds'] : [40, st['roundSeconds'] / 2].max
        room['phaseDeadline'] = Time.now.to_i + sec
      else
        room['phaseDeadline'] = nil
      end
    end

    def check_timer_locked(room)
      return unless room['status'] == 'playing' && room['phaseDeadline']
      return if Time.now.to_i < room['phaseDeadline']
      force_advance_locked(room, true)
      save_snapshot_locked
    end

    def force_advance_locked(room, timeout_penalty = false)
      g = room['game']
      return unless g && !g['finished']
      if room['phaseMode'] == 'plan'
        Engine.humans_alive(g).each do |c|
          next if room['submitted'][c['id']]
          if timeout_penalty
            c['mgmt'] = Engine.clamp(c['mgmt'] - 3, 0.0, 100.0)
            c['rep']['timeouts'] += 1
          end
          c['inbox'].each do |it|
            next if it['done']
            def_i = it['kind'] == 'crisis' ? 2 : (it['opts'].length - 1)
            Engine.choose(g, c, it, def_i)
          end
          if c['mini'] && !c['mini']['done']
            Engine.mini_result(g, c, { 'skip' => true })
          elsif c['mini'] && c['mini']['awaitAccept']
            Engine.accept_pitch(g, c, false)
          end
          if c['caseItem'] && !c['caseItem']['done']
            Engine.choose(g, c, c['caseItem'], c['caseItem']['opts'].length - 1)
          end
          d = c['dec'] || Engine.default_decision(g, c)
          d['plan'] = [] unless Engine.plan_check(g, c, d)['ok']
          unless Engine.budget_check(g, c, d)['ok']
            keep_plan = d['plan']
            keep_res = d['research']
            d = Engine.default_decision(g, c)
            d['plan'] = keep_plan
            d['research'] = keep_res
            d['ch'] = { 'social' => 0, 'search' => 0, 'pr' => 0, 'partners' => 0 } unless Engine.budget_check(g, c, d)['ok']
          end
          c['dec'] = d
          room['submitted'][c['id']] = true
        end
        maybe_resolve_round_locked(room, true)
      elsif room['phaseMode'] == 'retro'
        Engine.humans_alive(g).each do |c|
          next if room['retroReady'][c['id']]
          r = g['results'] && g['results']['per'][c['id']]
          if r && r['picked'].nil?
            r['picked'] = -1
            c['rep']['conclusions'] << { 'r' => g['round'], 'ok' => false, 't' => 'Вывод пропущен', 'cat' => 'Аналитика' }
          end
          room['retroReady'][c['id']] = true
        end
        maybe_advance_round_locked(room, true)
      end
    end

    def maybe_resolve_round_locked(room, force = false)
      g = room['game']
      alive_h = Engine.humans_alive(g)
      return unless force || alive_h.all? { |c| room['submitted'][c['id']] }
      Engine.resolve_round(g)
      room['phaseMode'] = 'retro'
      room['retroReady'] = {}
      set_deadline_locked(room)
      bump_locked(room)
    end

    def maybe_advance_round_locked(room, force = false)
      g = room['game']
      alive_h = Engine.humans_alive(g)
      return unless force || alive_h.empty? || alive_h.all? { |c| room['retroReady'][c['id']] }
      Engine.next_round(g)
      if g['finished']
        room['status'] = 'finished'
        room['phaseMode'] = 'finished'
        room['phaseDeadline'] = nil
      else
        room['phaseMode'] = 'plan'
        room['submitted'] = {}
        room['retroReady'] = {}
        set_deadline_locked(room)
      end
      bump_locked(room)
    end

    def apply_decision_patch(g, c, patch)
      return unless patch.is_a?(Hash)
      d = c['dec'] || Engine.default_decision(g, c)
      d['price'] = [0.5, patch['price'].to_f].max.round(1) if patch.key?('price') && patch['price'].to_f > 0
      d['discount'] = Engine.clamp(patch['discount'].to_f, 0.0, 0.3) if patch.key?('discount')
      d['tiers'] = !!patch['tiers'] if patch.key?('tiers')
      if patch['ch'].is_a?(Hash)
        Engine.data['channels'].each do |ch|
          cid = ch['id']
          d['ch'][cid] = [0, patch['ch'][cid].to_i].max if patch['ch'].key?(cid)
        end
      end
      d['units'] = patch['units'].to_i if patch.key?('units')
      d['buy'] = [0, patch['buy'].to_i].max if patch.key?('buy')
      if patch['bids'].is_a?(Hash)
        d['bids'] = {}
        patch['bids'].each { |k, v| d['bids'][k.to_s] = [0, v.to_i].max }
      end
      d['loan'] = [0, patch['loan'].to_i].max if patch.key?('loan')
      d['repay'] = [0, patch['repay'].to_i].max if patch.key?('repay')
      d['hire'] = patch['hire'].select { |r| Engine.data['roles'].key?(r) }.first(5) if patch['hire'].is_a?(Array)
      d['fire'] = patch['fire'].map(&:to_s).first(5) if patch['fire'].is_a?(Array)
      d['overtime'] = !!patch['overtime'] if patch.key?('overtime')
      d['bet'] = !!patch['bet'] if patch.key?('bet')
      d['enter'] = !!patch['enter'] if patch.key?('enter')
      if patch['research'].is_a?(Array)
        d['research'] = patch['research'].select { |r| r.is_a?(Hash) && Engine.data['research'].key?(r['type']) }.map do |r|
          { 'type' => r['type'], 'card' => r['card'], 'seg' => r['seg'] }
        end
      end
      if patch['plan'].is_a?(Array)
        d['plan'] = patch['plan'].select { |p| p.is_a?(Hash) && p['id'] }.map { |p| { 'id' => p['id'].to_s, 'fast' => !!p['fast'] } }
      end
      c['dec'] = d
    end

    def find_hyp(k)
      return nil unless k
      Engine.data['hypotheses'].find { |h| h['k'] == k }
    end

    def build_client_payload_locked(room, player_token, host_token)
      g = room['game']
      my_slot = player_token ? room['slots'].find { |s| s['occupied'] && s['playerToken'] == player_token } : nil
      my_company = (g && player_token) ? find_company_by_token(room, player_token) : nil
      is_host = host_or_slot1?(room, host_token || player_token)

      slots_public = room['slots'].map do |s|
        co = (g && s['occupied']) ? find_company_by_token(room, s['playerToken']) : nil
        {
          'slot' => s['slot'],
          'occupied' => s['occupied'],
          'name' => s['name'],
          'product' => s['product'],
          'isMe' => !!(my_slot && my_slot['slot'] == s['slot']),
          'submitted' => co ? !!room['submitted'][co['id']] : false,
          'retroReady' => co ? !!room['retroReady'][co['id']] : false,
          'dead' => co ? !!co['dead'] : false
        }
      end

      payload = {
        'code' => room['code'],
        'status' => room['status'],
        'solo' => room['solo'],
        'version' => room['version'],
        'phaseMode' => room['phaseMode'],
        'phaseDeadline' => room['phaseDeadline'],
        'serverTime' => Time.now.to_i,
        'settings' => room['settings'],
        'slots' => slots_public,
        'mySlot' => my_slot ? my_slot['slot'] : nil,
        'isHost' => is_host,
        'allHumansDead' => g ? Engine.humans_alive(g).empty? : false
      }

      if g
        payload['game'] = Engine.sanitize_for_client(g, my_company ? my_company['id'] : nil)
        if my_company && my_company['dec']
          payload['checks'] = {
            'plan' => Engine.plan_check(g, my_company, my_company['dec']),
            'budget' => Engine.budget_check(g, my_company, my_company['dec'])
          }
        end
      end
      payload
    end

    def find_room_locked(code)
      return nil unless code
      @rooms[code.to_s.strip.upcase]
    end

    def find_company_by_token(room, player_token)
      return nil unless room['game'] && player_token
      room['game']['companies'].find { |c| c['human'] && c['playerId'] == player_token }
    end

    def host?(room, token)
      token && !token.empty? && room['hostToken'] == token
    end

    def host_or_slot1?(room, token)
      return true if host?(room, token)
      s1 = room['slots'][0]
      s1 && s1['occupied'] && s1['playerToken'] == token
    end

    def update_last_seen_locked(room, player_token)
      s = room['slots'].find { |x| x['occupied'] && x['playerToken'] == player_token }
      s['lastSeen'] = Time.now.to_i if s
    end

    def bump_locked(room)
      room['version'] += 1
      room['updatedAt'] = Time.now.to_i
    end

    def generate_code_locked
      loop do
        code = 4.times.map { CODE_CHARS.sample }.join
        return code unless @rooms.key?(code)
      end
    end

    def clean_str(val, max_len)
      return nil unless val.is_a?(String)
      s = val.strip.gsub(/\s+/, ' ')[0, max_len]
      s.empty? ? nil : s
    end

    def random_company_name
      Engine.data['companyWords'].sample
    end

    def random_product_name
      Engine.data['productWords'].sample
    end

    def cleanup_expired_locked
      cutoff = Time.now.to_i - MAX_ROOM_AGE_SEC
      @rooms.delete_if { |_k, r| (r['updatedAt'] || 0) < cutoff }
    end

    def save_snapshot_locked
      return unless @snapshot_path
      FileUtils.mkdir_p(File.dirname(@snapshot_path))
      tmp = "#{@snapshot_path}.tmp"
      File.write(tmp, JSON.generate(@rooms), encoding: 'UTF-8')
      File.rename(tmp, @snapshot_path)
    rescue StandardError
      nil
    end

    def load_snapshot
      raw = File.read(@snapshot_path, encoding: 'UTF-8')
      parsed = JSON.parse(raw)
      @rooms = parsed if parsed.is_a?(Hash)
      cleanup_expired_locked
    rescue StandardError
      @rooms = {}
    end
  end
end
