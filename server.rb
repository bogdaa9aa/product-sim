# frozen_string_literal: true

require 'webrick'
require 'json'
require 'uri'
require_relative 'game/rooms'

module ProductSim
  class WebApp
    PUBLIC_DIR = File.expand_path('public', __dir__)
    MIME_TYPES = {
      '.html' => 'text/html; charset=utf-8',
      '.css' => 'text/css; charset=utf-8',
      '.js' => 'application/javascript; charset=utf-8',
      '.json' => 'application/json; charset=utf-8',
      '.svg' => 'image/svg+xml',
      '.png' => 'image/png',
      '.ico' => 'image/x-icon'
    }.freeze

    attr_reader :manager

    def initialize(manager = nil)
      snapshot = ENV['PSIM_SNAPSHOT'] || File.expand_path('data/rooms_snapshot.json', __dir__)
      @manager = manager || RoomManager.new(snapshot)
      @meta_cache = build_meta_json
    end

    def handle(req, res)
      path = req.path.to_s
      method = req.request_method.to_s.upcase

      if path == '/api/health' && method == 'GET'
        return json_resp(res, 200, { 'ok' => true, 'time' => Time.now.to_i })
      end

      if path == '/api/meta' && method == 'GET'
        res.status = 200
        res['Content-Type'] = 'application/json; charset=utf-8'
        res['Cache-Control'] = 'no-store'
        res.body = @meta_cache
        return
      end

      if path == '/api/rooms' && method == 'POST'
        body = parse_json(req)
        return json_resp(res, 400, { 'ok' => false, 'error' => 'Неверный формат запроса' }) unless body
        result = @manager.create_room(body)
        return json_resp(res, result['ok'] ? 200 : 400, result)
      end

      if (m = path.match(%r{\A/api/rooms/([A-Za-z0-9]+)/([a-z]+)\z}))
        code = m[1]
        sub = m[2]
        p_token = header_or_param(req, 'X-Player-Token', 'playerToken')
        h_token = header_or_param(req, 'X-Host-Token', 'hostToken')

        if sub == 'state' && method == 'GET'
          since_v = req.query['v'] ? req.query['v'].to_i : nil
          if since_v && since_v > 0
            deadline = Time.now + 6.0
            while Time.now < deadline
              cur_v = @manager.room_version(code)
              break if cur_v.nil? || cur_v != since_v
              sleep 0.2
            end
          end
          st = @manager.get_state(code, p_token, h_token)
          return json_resp(res, 404, { 'ok' => false, 'error' => 'Комната не найдена' }) unless st
          return json_resp(res, 200, { 'ok' => true, 'state' => st })
        end

        body = parse_json(req)
        return json_resp(res, 400, { 'ok' => false, 'error' => 'Неверный формат JSON' }) unless body

        case [sub, method]
        when ['join', 'POST']
          r = @manager.join_slot(code, body.merge('playerToken' => p_token || body['playerToken']))
          status = r['ok'] ? 200 : (r['error'].to_s.include?('занят') ? 409 : 400)
          return json_resp(res, status, r)
        when ['leave', 'POST']
          r = @manager.leave_slot(code, p_token || body['playerToken'])
          return json_resp(res, r['ok'] ? 200 : 400, r)
        when ['settings', 'POST']
          r = @manager.update_settings(code, h_token || body['hostToken'], body)
          return json_resp(res, r['ok'] ? 200 : 403, r)
        when ['start', 'POST']
          r = @manager.start_game(code, h_token || p_token || body['hostToken'] || body['playerToken'])
          return json_resp(res, r['ok'] ? 200 : 400, r)
        when ['action', 'POST']
          r = @manager.handle_action(code, p_token || body['playerToken'], h_token || body['hostToken'], body)
          return json_resp(res, r['ok'] ? 200 : 400, r)
        end
      end

      return serve_static(req, res) if method == 'GET' || method == 'HEAD'
      json_resp(res, 404, { 'ok' => false, 'error' => 'Не найдено' })
    rescue StandardError => e
      warn "[Server Error] #{e.class}: #{e.message}\n#{e.backtrace.first(5).join("\n")}"
      json_resp(res, 500, { 'ok' => false, 'error' => 'Внутренняя ошибка сервера' })
    end

    private

    def build_meta_json
      d = Engine.data
      meta = {
        'cfg' => d['cfg'],
        'roles' => d['roles'],
        'channels' => d['channels'],
        'types' => d['types'],
        'industries' => d['industries'],
        'presets' => d['presets'],
        'stages' => d['stages'],
        'mentors' => d['mentors'],
        'goals' => d['goals'],
        'scenarios' => d['scenarios'],
        'companyWords' => d['companyWords'],
        'productWords' => d['productWords'],
        'research' => d['research'],
        'args' => d['args'],
        'interviewQuestions' => d['interviewQuestions'],
        'hypotheses' => d['hypotheses'],
        'glossary' => d['glossary']
      }
      JSON.generate(meta)
    end

    def parse_json(req)
      raw = req.body.to_s.dup.force_encoding('UTF-8')
      return {} if raw.strip.empty?
      JSON.parse(raw)
    rescue JSON::ParserError
      nil
    end

    def header_or_param(req, header_name, query_name)
      val = req.header[header_name.downcase]&.first
      val = req.query[query_name] if (val.nil? || val.empty?) && req.query
      (val && !val.empty?) ? val : nil
    end

    def json_resp(res, status, obj)
      res.status = status
      res['Content-Type'] = 'application/json; charset=utf-8'
      res['Cache-Control'] = 'no-store'
      res.body = JSON.generate(obj)
    end

    def serve_static(req, res)
      rel = URI.decode_www_form_component(req.path.to_s.sub(%r{\A/}, ''))
      rel = 'index.html' if rel.empty? || !rel.include?('.')
      full = File.expand_path(rel, PUBLIC_DIR)
      unless full.start_with?(PUBLIC_DIR + '/') && File.file?(full)
        full = File.join(PUBLIC_DIR, 'index.html')
      end
      unless File.file?(full)
        res.status = 404
        res['Content-Type'] = 'text/plain; charset=utf-8'
        res.body = 'Not Found'
        return
      end
      ext = File.extname(full)
      mime = MIME_TYPES[ext] || 'application/octet-stream'
      res.status = 200
      res['Content-Type'] = mime
      res['Cache-Control'] = ext == '.html' ? 'no-cache' : 'public, max-age=300'
      res.body = mime.include?('charset=utf-8') ? File.read(full, encoding: 'UTF-8') : File.binread(full)
    end
  end
end

if __FILE__ == $PROGRAM_NAME
  port = (ENV['PORT'] || 8080).to_i
  app = ProductSim::WebApp.new
  server = WEBrick::HTTPServer.new(
    BindAddress: '0.0.0.0',
    Port: port,
    MaxClients: 200,
    AccessLog: [],
    Logger: WEBrick::Log.new($stderr, WEBrick::Log::WARN)
  )
  server.mount_proc('/') { |req, res| app.handle(req, res) }
  trap('INT') { server.shutdown }
  trap('TERM') { server.shutdown }
  puts "Product-Sim server listening on http://localhost:#{port}"
  $stdout.flush
  server.start
end
