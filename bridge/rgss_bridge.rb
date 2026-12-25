# frozen_string_literal: true

# mkxp-z clears Ruby's load path before executing its preload scripts.
$LOAD_PATH.unshift(File.expand_path("Runtime/stdlib"))
require "weakref"
require File.expand_path("rgss_protocol", File.dirname(__FILE__))
require File.expand_path("save_overlay", File.dirname(__FILE__))
require File.expand_path("rgss_menu_mirror", File.dirname(__FILE__))
require File.expand_path("rgss_battle_mirror", File.dirname(__FILE__))
require File.expand_path("rgss_warp", File.dirname(__FILE__))

module RGSSBridge
  ACTOR_FIELDS = %i[x y real_x real_y direction pattern tile_id character_name
                    character_hue opacity blend_type through transparent].freeze
  CHARACTER_NAME_FIELD = ACTOR_FIELDS.index(:character_name)
  PICTURE_FIELDS = %i[number name origin x y zoom_x zoom_y opacity blend_type angle].freeze
  AUDIO_CALLS = %i[bgm_play bgm_stop bgm_fade bgs_play bgs_stop bgs_fade
                   me_play me_stop me_fade].freeze
  LOOT_COMMANDS = { command_125: [:gold, "金钱"], command_126: [:item, "物品"],
                    command_127: [:weapon, "武器"], command_128: [:armor, "防具"] }.freeze

  class << self
    def start
      @clock = FrameClock.new
      @keys = InputEdges.new
      @sounds = {}
      @classic_maps = ENV.fetch("RMHD2D_CLASSIC_MAPS", "").split(",").map(&:to_i)
      @map_requests = ENV.fetch("RMHD2D_MAP_REQUESTS")
      @windows = {}
      @toasts = []
      @toast_id = 0
      @framebuffer_reads = 0
      @verify_menu = ENV["RMHD2D_VERIFY_MENU"] == "1"
      @dialogue = dialogue_profile
      @failed_observers = {}
      @map_video = Hash.new { |maps, id| maps[id] = Hash.new(0) }
      @channel = Channel.new(Integer(ENV.fetch("RMHD2D_PORT", "0")), @keys)
      start_warp(ENV["RMHD2D_START_WARP"])
      @input_codes = BUTTONS.select { |key| Input.const_defined?(key) }
                           .to_h { |key| [Input.const_get(key), key] }
      RGSSSaveOverlay.install(ENV.fetch("RMHD2D_SAVE_DIR"), ENV.fetch("RMHD2D_SAVE_PICTURE_DIR"),
                              ENV.fetch("RMHD2D_GAME_SOURCE"), Dir.pwd)
      # A script can alias a native update method while its archive is loading.
      # Install after those aliases so they cannot point back to our prepend.
      startup = TracePoint.new(:call) do |event|
        next unless event.method_id == :main && defined?(Scene_Map) && $scene && event.self.equal?($scene)

        event.disable
        guard(:hooks) do
          install_runtime_hooks
          install_game_hooks
          File.write(ENV.fetch("RMHD2D_PORT_FILE"), "#{@channel.port}\n")
        end
      end
      @started = true
      startup.enable
    end

    def install_runtime_hooks
      # The variable Noto font defaults to a hairline in the classic renderer.
      if File.file?("Fonts/NotoSansSC-VF.ttf") && Font.respond_to?(:default_bold=)
        Font.default_bold = true
      end
      input = install_hook(Input.singleton_class, InputHook)
      graphics = install_hook(Graphics.singleton_class, GraphicsHook)
      raise "The RGSS input or graphics hooks could not be installed" unless input && graphics

      install_hook(Audio.singleton_class, AudioHook)
      install_hook(Window, WindowHook)
      install_hook(Bitmap, RGSSMenuMirror::BitmapSource)
    end

    def strict_verify?
      ENV["RMHD2D_STRICT_VERIFY"] == "1"
    end

    def report(error)
      trace = error.full_message(highlight: false)
      File.open(ENV.fetch("RMHD2D_ERROR_LOG", "bridge-error.log"), "ab") do |log|
        log.puts(trace)
      end
    rescue IOError, SystemCallError
      warn(trace)
    end

    def bridge_failure(error, capability = nil, unwind: false)
      unless error.instance_variable_defined?(:@rmhd2d_reported)
        report(error)
        error.instance_variable_set(:@rmhd2d_reported, true) unless error.frozen?
      end
      raise error if strict_verify? && !unwind

      if capability
        (@failed_observers ||= {})[capability] = true
        @channel&.disable_capability(capability)
      end
      nil
    end

    def guard(capability = nil, unwind: false)
      yield
    rescue StandardError => error
      bridge_failure(error, capability, unwind: unwind)
    end

    def observer_failed?(name)
      @failed_observers&.key?(name)
    end

    def hook_methods(hook)
      hook.instance_methods + hook.private_instance_methods
    end

    HOST_REQUIRED_ARITY = {
      [RGSSBattleMirror::StatusHook, :refresh] => (0..1),
      [RGSSBattleMirror::SpriteHook, :damage] => (2..4),
      [RGSSBattleMirror::SpriteHook, :animation] => (2..4),
      [RGSSBattleMirror::HelpHook, :set_enemy] => (1..1),
    }.freeze

    def host_arity_supported?(host_method, hook, name)
      allowed = HOST_REQUIRED_ARITY[[hook, name]]
      return true unless allowed

      # Engine bindings can report a generic variadic signature.
      return true if host_method.arity < 0 && !host_method.source_location

      parameters = host_method.parameters
      return false if hook == RGSSBattleMirror::StatusHook && parameters.any? { |kind, _| kind == :keyreq }

      allowed.cover?(parameters.count { |kind, _| kind == :req })
    end

    def supports_hook?(target, name, hook)
      # A forwarding hook accepts every positional arity and keyword shape,
      # including call sites that reach an inherited or private host method.
      host_method = target.instance_method(name)
      hook.instance_method(name).parameters.map(&:first) == %i[rest keyrest block] &&
        host_arity_supported?(host_method, hook, name)
    rescue NameError
      false
    end

    def install_hook(target, hook)
      return false unless target.is_a?(Module)
      return true if target.ancestors.include?(hook)

      missing = hook_methods(hook).reject { |name| supports_hook?(target, name, hook) }
      unless missing.empty?
        warn("Jionghun Relief skipped #{hook} on #{target}: #{missing.join(', ')}")
        return false
      end

      target.prepend(hook)
      true
    end

    def install_named_hook(name, hook)
      install_hook(Object.const_get(name, false), hook) if Object.const_defined?(name, false)
    end

    def install_game_hooks
      return if !@started || @game_hooks_installed || !defined?(Scene_Map) || !$scene

      install_named_hook(:Scene_Map, MapTransferHook)
      install_warp_hooks
      install_named_hook(:Window_FukiMessage, FukiHook)
      install_named_hook(:Window_Message, MessageHook)
      %i[Window_Cg Window_Card Window_Cardbook Window_Status].each do |name|
        install_named_hook(name, RGSSMenuMirror::ArtworkWindow)
      end
      RGSSBattleMirror.install(@channel)
      if defined?(Interpreter)
        install_named_hook(:Interpreter, InterpreterHook)
        toast_methods = LOOT_COMMANDS.keys + %i[command_315 command_316]
        @toast_sources = toast_methods.filter_map do |name|
          next unless supports_hook?(Interpreter, name, ToastHook)

          path, = Interpreter.instance_method(name).source_location
          [name, path] if path&.match?(/\A(?:Section101|101:.*)\z/) && defined?($不显示金钱窗口)
        end.to_h
        install_named_hook(:Interpreter, ToastHook) unless @toast_sources.empty?
      end
      @game_hooks_installed = true
    end

    def input_tick
      return unless @started

      @channel.poll
      guard(:speed) { apply_speed } unless observer_failed?(:speed)
      @keys.tick
    end

    def apply_speed
      return unless remote? || @controlled_speed

      @controlled_speed = remote?
      if RGSSBattleMirror.in_scene?
        guard(:native_battle) { RGSSBattleMirror.sync_channel_speed(@channel.speed) }
        return
      end
      rate = (40 * @channel.speed).round
      Graphics.frame_rate = rate if Graphics.frame_rate != rate
    end

    def with_message_window(owner)
      previous = @message_owner
      @message_owner = owner
      yield
    ensure
      @message_owner = previous
    end

    def message_window?(window)
      window.instance_variable_defined?(:@rmhd2d_dialogue_window) ||
        (defined?(Window_Message) && window.is_a?(Window_Message)) ||
        (defined?(Window_FukiMessage) && window.is_a?(Window_FukiMessage))
    end

    def remote?
      @started && @channel.connected?
    end

    def key_query(operation, code)
      @keys.public_send(operation, @input_codes[code])
    end

    def direction(operation)
      @keys.public_send(operation)
    end

    def fields(object, keys)
      result = {}
      keys.each { |key| result[key] = object.public_send(key) }
      result
    end

    def rgba(value, fourth)
      value ? [value.red, value.green, value.blue, value.public_send(fourth)] : [0, 0, 0, 0]
    end

    def page_index(event)
      page = event&.instance_variable_get(:@page)
      return unless page

      pages = event.instance_variable_get(:@event).pages
      index = pages.index { |candidate| candidate.equal?(page) }
      index && index + 1
    end

    def character_state(character)
      peak = character.instance_variable_get(:@jump_peak).to_i
      count = character.instance_variable_get(:@jump_count).to_i
      fields(character, ACTOR_FIELDS).merge(
        grid_x: character.real_x / 128.0, grid_y: character.real_y / 128.0,
        jump_height: (peak * peak - (count - peak)**2) / 2,
        always_on_top: !!character.instance_variable_get(:@always_on_top)
      )
    end

    def picture_states(first = 1)
      $game_screen.pictures[first, 50].filter_map do |picture|
        next if picture.name.empty? || picture.opacity <= 0

        fields(picture, PICTURE_FIELDS).merge(tone: rgba(picture.tone, :gray))
      end
    end

    def interpreter_position
      interpreter = $game_system&.map_interpreter
      return {} unless interpreter && interpreter.running?

      id = interpreter.instance_variable_get(:@event_id).to_i
      { event_id: id, page_index: page_index($game_map.events[id]),
        command_index: interpreter.instance_variable_get(:@index) }
    end

    def format_text(text)
      text = text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
      # Expand variables and actor names before stripping window control codes.
      12.times do
        expanded = text.gsub(/\\v\[(\d+)\]/i) { $game_variables[Regexp.last_match(1).to_i].to_s }
        break if expanded == text

        text = expanded
      end
      text.gsub(/\\n\[(\d+)\]/i) { $game_actors[Regexp.last_match(1).to_i]&.name.to_s }
          .gsub(/\\\\|\\\/\r?\n?|\\c\[\d+\]|\\a(?:\[\w+\])?|\\g/i) { |code| code == "\\\\" ? "\\" : "" }
    end

    def dialogue_profile
      profile = JSON.parse(ENV.fetch("RMHD2D_DIALOGUE", "{}"))
      profile.is_a?(Hash) ? profile : {}
    rescue JSON::ParserError
      {}
    end

    def dialogue_global(name)
      TOPLEVEL_BINDING.eval(name) if name.is_a?(String) && name.match?(/\A\$[A-Za-z_]\w*\z/)
    end

    def refresh_message(window)
      unless observer_failed?(:dialogue)
        guard(:dialogue) do
          window.instance_variable_set(:@rmhd2d_message, message_content)
          window.instance_variable_set(:@rmhd2d_message_ended, false)
        end
      end
      with_message_window(window) { yield }
    end

    def fuki_profile(window)
      data = window.instance_variable_get(:@rmhd2d_message)
      return unless data

      if data[:speaker].empty? && (!@dialogue["require_name_window"] || window.instance_variable_get(:@name_win))
        data[:speaker] = RGSSMenuMirror.string(dialogue_global(@dialogue["speaker_var"]))
      end
      face_folder = @dialogue["face_folder"]
      if face_folder.is_a?(String) && face_folder.match?(/\A[\w-]+\z/)
        face = RGSSMenuMirror.string(dialogue_global(@dialogue["face_var"]))
        if !face.empty?
          face = $game_temp.namebmp&.[](face) || face if $game_temp.respond_to?(:namebmp)
          data[:portrait] = { path: "Graphics/#{face_folder}/#{face}" }
        end
      elsif window.instance_variable_get(:@name_win) && window.instance_variable_get(:@face_pic_txt) == 1
        bitmap = window.instance_variable_get(:@name_contents)&.bitmap
        path = RGSSMenuMirror.asset(bitmap)
        data[:portrait] = { path: path, region: [0, 0, bitmap.width, bitmap.height] } if path
      end
      data[:target] = fuki_target(window.instance_variable_get(:@character)) if $mes_id && $mes_id != ""
    end

    def message_content
      text = $game_temp.message_text.to_s
      choice_start = $game_temp.choice_start
      choice_max = $game_temp.choice_max
      options = []
      if choice_max.positive?
        lines = text.split("\n", -1)
        options = (lines[choice_start, choice_max] || []).map { |line| format_text(line).strip }
        text = lines.first(choice_start).join("\n")
      end
      @message_id = @message_id.to_i + 1
      body = format_text(text).strip
      label = /\A【([^】\n]+)】[ \t]*\r?\n/.match(body) if @dialogue.fetch("bracket_speaker", true)
      interpreter_position.merge(id: @message_id, text: label ? label.post_match : body,
                                 speaker: label ? label[1] : "", choices: options)
    end

    def fuki_target(character)
      return { kind: "player" } if character && character.equal?($game_player)
      return { kind: "event", event_id: character.id } if character.respond_to?(:id) && $game_map.events[character.id].equal?(character)

      nil
    end

    def message_state
      return if observer_failed?(:dialogue)

      window = $scene.instance_variable_get(:@message_window)
      data = window&.instance_variable_get(:@rmhd2d_message)
      return unless data && !window.disposed? && window.visible

      fuki = defined?(Window_FukiMessage) && window.is_a?(Window_FukiMessage)
      drawing = fuki && window.instance_variable_get(:@contents_drawing)
      number_window = window.instance_variable_get(:@input_number_window)
      fading = !!window.instance_variable_get(:@rmhd2d_message_ended)
      gold_window = window.instance_variable_get(:@gold_window)
      data.merge(
        fading: fading, gold: gold_window && !gold_window.disposed? ? $game_party.gold : nil,
        choices: fading ? [] : data[:choices],
        choice_index: window.index,
        target: fuki && data[:target] ? fuki_target(window.instance_variable_get(:@character)) || data[:target] : nil,
        opacity: fading ? [window.contents_opacity, window.opacity].min : window.contents_opacity,
        ready: !fading && !window.instance_variable_get(:@fade_in) && !drawing,
        number: number_window&.number,
        number_index: number_window&.index,
        number_digits: $game_temp.num_input_digits_max
      )
    rescue StandardError => error
      bridge_failure(error, :dialogue)
    end

    def track_window(window)
      window.instance_variable_set(:@rmhd2d_dialogue_window, true) if @message_owner
      @windows[window.object_id] = WeakRef.new(window)
    end

    def untrack_window(window)
      @windows.delete(window.object_id)
    end

    def custom_windows
      # Ownership is independent of dialogue data and survives child detachment.
      owner = $scene.instance_variable_get(:@message_window)
      owner&.instance_variables&.each do |name|
        child = owner.instance_variable_get(name)
        child.instance_variable_set(:@rmhd2d_dialogue_window, true) if child.is_a?(Window)
      end
      width, height = Graphics.width, Graphics.height
      @windows.delete_if { |_, reference| !reference.weakref_alive? }
      @windows.filter_map do |id, reference|
        window = reference.__getobj__
        next if message_window?(window) || window.disposed? || !window.visible
        # Dialogue has a native mirror. Only an active custom selector needs
        # framebuffer-backed input UI; decorative Window_Base instances do not.
        next unless window.respond_to?(:index) && window.index.is_a?(Integer) && window.index >= 0 && window.active
        next if window.opacity <= 0 && window.contents_opacity <= 0

        x, y = window.x, window.y
        left = top = 0
        right, bottom = width, height
        if (viewport = window.viewport)
          next if viewport.disposed? || !viewport.visible

          rect = viewport.rect
          x += rect.x - viewport.ox
          y += rect.y - viewport.oy
          left, top = [0, rect.x].max, [0, rect.y].max
          right, bottom = [width, rect.x + rect.width].min, [height, rect.y + rect.height].min
        end
        right, bottom = [right, x + window.width].min, [bottom, y + window.height].min
        x, y = [x, left].max, [y, top].max
        next unless right > x && bottom > y

        { id: id, name: window.class.name, rect: [x, y, right - x, bottom - y] }
      rescue WeakRef::RefError
        nil
      end
    end

    def toast_enabled?(command)
      !observer_failed?(:toast) && @toast_sources.key?(command) && $scene.is_a?(Scene_Map) && !@frozen &&
        hd_map?($game_map.map_id)
    end

    def with_toast(command)
      previous = @toast_wait
      wait = guard(:toast) { { path: @toast_sources.fetch(command), command: command.to_s, shown: false } }
      @toast_wait = wait
      result = yield
      [result, wait && wait[:shown]]
    ensure
      @toast_wait = previous
    end

    def skip_toast_wait?
      return false unless @toast_wait

      origin = caller_locations(2, 1).first
      return false unless origin&.path == @toast_wait[:path] && origin.base_label == @toast_wait[:command]

      @toast_wait[:shown] = true
    rescue StandardError => error
      bridge_failure(error, :toast)
    end

    def toast(kind, title, name, icon, amount)
      @toast_id += 1
      @toasts << { id: @toast_id, kind: kind, title: title,
                   item_name: name.to_s.dup.force_encoding(Encoding::UTF_8).scrub,
                   icon_name: icon.to_s.dup.force_encoding(Encoding::UTF_8).scrub, amount: amount }
    end

    def event_updates(events, epoch, rendered_map)
      # The client may have missed the first packet while its map was exporting.
      # Its render acknowledgement establishes a fresh baseline, as does reconnect.
      # Input polling can replace the peer entirely between two frames.
      generation = [epoch, rendered_map, @channel.connection_id]
      full = generation != @event_generation
      @event_generation = generation
      @event_signatures = {} if full
      changes = []
      removed = []
      @event_signatures.delete_if do |id, _|
        missing = !events.key?(id)
        removed << id if missing
        missing
      end
      # Compare in one scratch buffer. Only a changed event keeps the buffer,
      # and its previous snapshot can then serve as scratch for the next event.
      signature = []
      events.each do |id, event|
        previous = @event_signatures[id]
        signature.clear
        # Keep the public getters in ACTOR_FIELDS order, including character_name.
        signature.push(event.x, event.y, event.real_x, event.real_y, event.direction, event.pattern,
                       event.tile_id, event.character_name, event.character_hue, event.opacity,
                       event.blend_type, event.through, event.transparent,
                       event.instance_variable_get(:@jump_peak), event.instance_variable_get(:@jump_count),
                       event.instance_variable_get(:@always_on_top), event.instance_variable_get(:@page)&.object_id)
        next if previous == signature

        # Scripts may mutate the character_name String without replacing it.
        signature[CHARACTER_NAME_FIELD] = signature[CHARACTER_NAME_FIELD].dup
        @event_signatures[id] = signature
        signature = previous || []
        changes << character_state(event).merge(id: id, page_index: page_index(event))
      end
      update = { events: changes, events_full: full }
      update[:removed_events] = removed unless removed.empty?
      update
    end

    # Predict only literal transfers on active touch/action event pages. This
    # hints the renderer and exporter, never runs a command or changes a map.
    def nearby_map
      return 0 if observer_failed?(:prefetch) || @channel.classic
      key = [@clock.epoch, $game_player.x, $game_player.y, $game_player.direction]
      return @nearby if key == @nearby_cell && @clock.seq - @nearby_tick < 20

      @nearby_cell, @nearby_tick = key, @clock.seq
      best = 9
      target = nil
      $game_map.events.each_value do |event|
        distance = (event.x - key[1]).abs + (event.y - key[2]).abs
        next if distance.zero? || distance >= best || ![0, 1, 2].include?(event.trigger) || !event.list
        # Ignore distant doors behind the player, never require facing a
        # threshold to start loading the room immediately next to it.
        dx, dy = event.x - key[1], event.y - key[2]
        behind = (key[3] == 2 && dy.negative?) || (key[3] == 8 && dy.positive?) ||
                 (key[3] == 4 && dx.positive?) || (key[3] == 6 && dx.negative?)
        next if distance > 2 && behind

        command = event.list.find { |entry| entry.code == 201 }
        next unless command && command.parameters[0] == 0

        id = command.parameters[1]
        next unless id.is_a?(Integer) && id.positive? && id != $game_map.map_id && !@classic_maps.include?(id)

        if @transfer && @transfer[:from_map] == id && @transfer[:to_map] == $game_map.map_id
          next if behind || (key[1] == @transfer[:x] && key[2] == @transfer[:y])
        end
        best, target = distance, id
      end
      File.open(@map_requests, "ab") { |file| file.puts(target) } if target && @nearby != target
      @nearby = target || 0
    end

    def world_state
      {
        display_x: $game_map.display_x, display_y: $game_map.display_y,
        nearby_map: guard(:prefetch) { nearby_map } || 0,
        screen: {
          tone: rgba($game_screen.tone, :gray), flash: rgba($game_screen.flash_color, :alpha),
          shake: $game_screen.shake, weather_type: $game_screen.weather_type,
          weather_max: $game_screen.weather_max, brightness: Graphics.brightness
        },
        player: character_state($game_player),
        panorama: { name: $game_map.panorama_name.to_s, hue: $game_map.panorama_hue },
        pictures: picture_states, message: message_state, interpreter: interpreter_position
      }.merge(event_updates($game_map.events, @clock.epoch, @channel.rendered_map))
    end

    def observe
      scene = $scene&.class
      map_id = $game_map&.map_id || 0
      @clock.observe(scene, map_id, $game_map)
      request_map(map_id)
      [scene&.name, map_id]
    end

    def request_map(map_id, explicit: false)
      return unless map_id.positive?

      if !explicit && @requested_map == map_id
        return if @channel.rendered_map == map_id || @export_failed == map_id || @classic_maps.include?(map_id)
        return unless File.file?(@export_error)

        @export_failures += 1
        if @export_failures >= 3
          @export_failed = map_id
          return
        end
      else
        @export_failures = 0
        @export_failed = nil
      end
      # Only a completed, failed export triggers a retry. A slow worker
      # never causes a switch to classic, and old failures expire on entry.
      File.open(@map_requests, "ab") do |file|
        file.puts(map_id)
        @export_error = "#{@map_requests}.#{file.pos}.failed"
      end
      @requested_map = map_id
    end

    def hd_map_scene?(scene, map_id)
      scene == "Scene_Map" && !@classic_fallback && !@channel.classic && @export_failed != map_id && !@classic_maps.include?(map_id)
    end

    def hd_map?(map_id)
      @channel.connected? && hd_map_scene?("Scene_Map", map_id) &&
        map_id.positive? && @channel.rendered_map == map_id
    end

    def native_menu?(scene)
      RGSSMenuMirror.native?(@channel, scene)
    end

    def classic_reason(scene, map_id)
      if RGSSBattleMirror.battle? || RGSSBattleMirror.gameover?
        return "manual" if @channel.classic

        return @channel.native_battle? ? nil : "scene"
      end
      if hd_map_scene?(scene, map_id)
        return hd_map?(map_id) ? nil : "loading"
      end
      return "transition" if @frozen_frame
      return nil if native_menu?(scene)
      return "scene" unless scene == "Scene_Map"
      return "map" if @classic_maps.include?(map_id) || @export_failed == map_id

      "manual"
    end

    # Only exported during the isolated save/load verification route.
    def save_signature
      fields = %i[@items @weapons @armors].map { |key| $game_party.instance_variable_get(key) }
      switches = $game_switches.instance_variable_get(:@data)
      { map: $game_map.map_id, cell: [$game_player.x, $game_player.y],
        party: $game_party.actors.map { |actor| [actor.id, actor.level, actor.hp, actor.sp] },
        gold: $game_party.gold, inventory: Digest::SHA256.hexdigest(Marshal.dump(fields)),
        switches: Digest::SHA256.hexdigest(Marshal.dump(switches)) }
    end

    def on_frame
      return unless @started

      @clock.tick
      @channel.poll
      guard(:speed) { apply_speed } unless observer_failed?(:speed)
      return if warping?

      guard(:native_battle) { RGSSBattleMirror.tick(@channel, @clock.seq) }
      if @classic_fallback
        publish_classic
        return
      end

      scene, map_id = observe
      if scene == "Scene_Map" && observer_failed?(:dialogue) && $game_temp&.message_window_showing
        publish_classic
        return
      end
      reason = classic_reason(scene, map_id)
      count_map_video(:frames, scene, map_id)
      count_map_video(:loading, scene, map_id) if reason == "loading"
      @last_scene, @last_map_id = scene, map_id
      @event_generation = nil unless @channel.connected?
      return unless @channel.writable?

      curtain = !@channel.classic && (@transferring_hd || (@black_transition && @frozen) ||
                (hd_map_scene?(scene, map_id) && (@frozen || reason == "loading")))
      state = envelope("state").merge(scene: scene, map_id: map_id, classic: reason,
                                       audio: audio_state, transfer: @transfer, speed: @channel.speed, curtain: !!curtain,
                                       debug: @channel.debug)
      @toasts.shift while @toasts.first && @toasts.first[:id] <= @channel.toast_ack
      state[:toasts] = @toasts unless @toasts.empty?
      if @channel.native_battle?
        battle_events = guard(:native_battle) { RGSSBattleMirror.queued_events }
        state[:battle_events] = battle_events if battle_events && !battle_events.empty?
      end
      if RGSSBattleMirror.battle? || RGSSBattleMirror.gameover?
        state[:battle] = guard(:native_battle) { RGSSBattleMirror.snapshot } if @channel.native_battle?
        state[:classic] = reason = "scene" unless @channel.native_battle? || @channel.classic
      elsif scene == "Scene_Map" && $game_player && $game_screen
        @backdrop_map = map_id if reason.nil?
        state.merge!(world_state)
        state[:windows] = custom_windows if reason.nil? && !curtain && @windows.size.positive?
      elsif native_menu?(scene)
        menu = guard(:native_menu) do
          RGSSMenuMirror.view($scene, @channel)&.merge(backdrop: @backdrop_map == map_id && hd_map?(map_id))
        end
        if menu
          state[:menu] = menu
        else
          state[:classic] = reason = "scene"
        end
      elsif scene == "Scene_Title"
        sprites = $scene.instance_variable_get(:@sprite)
        command = $scene.instance_variable_get(:@command_window)
        state[:title] = { index: $scene.instance_variable_get(:@command_index) || command&.index,
                          ready: !sprites.is_a?(Array) || sprites[0].opacity >= 255 }
      end
      @backdrop_map = nil unless scene == "Scene_Map" || RGSSMenuMirror::SCENES.key?(scene)
      capture_frame = !curtain && !RGSSBattleMirror.native?(@channel) &&
                      ((reason && !@frozen) || !state.fetch(:windows, []).empty?)
      images = capture_frame ? [capture] : []
      if @verify_menu
        if %w[Scene_Map Scene_Save].include?(scene) && $game_party && $game_map && $game_player
          state[:save_signature] = save_signature
        end
        state[:framebuffer_reads] = @framebuffer_reads
        state[:map_video] = @map_video
      end
      if @fast_arrival == map_id && scene == "Scene_Map" && !@frozen && !@transferring_hd && !@channel.classic
        state[:arrival_ready] = true if reason == "loading" && state[:events_full]
        @fast_arrival = nil if reason.nil?
      end
      @channel.send_packet(state, images)
    rescue StandardError => error
      bridge_failure(error)
      @classic_fallback = true
      @channel.disable_capability(:native_menu)
      @channel.disable_capability(:native_battle)
    end

    def publish_classic
      return unless @channel.writable?

      scene, map_id = $scene&.class, $game_map&.map_id || 0
      @clock.observe(scene, map_id, $game_map)
      @event_generation = nil
      @channel.send_packet(envelope("state").merge(scene: scene&.name, map_id: map_id, classic: "bridge",
                                                   debug: @channel.debug, speed: @channel.speed), [capture])
    end

    def envelope(kind)
      { kind: kind, seq: @clock.seq, epoch: @clock.epoch, fps: Graphics.frame_rate }
    end

    def capture(path = nil)
      @framebuffer_reads += 1 unless path
      bitmap = path ? Bitmap.new(path) : Graphics.snap_to_bitmap
      { width: bitmap.width, height: bitmap.height, rgba: bitmap.raw_data }
    ensure
      bitmap&.dispose
    end

    def count_map_video(action, scene = $scene&.class&.name, map_id = $game_map&.map_id || 0)
      @map_video[map_id][action] += 1 if @verify_menu && hd_map_scene?(scene, map_id)
    end

    def send_curtain(scene, map_id, warp: false)
      @channel.send_packet(envelope("curtain").merge(scene: scene, map_id: map_id, warp: warp), [], urgent: true)
    end

    def quick_transfer?
      @transferring_hd && @black_transition && @channel.connected? && !@channel.classic &&
        @transfer && @transfer[:from_map] == @channel.rendered_map &&
        @transfer[:to_map] == $game_map.map_id && !warping?
    end

    def finish_portal
      @fast_arrival = $game_map.map_id
    end

    def with_map_transfer(target)
      @fast_arrival = nil
      @transferring_hd = guard do
        @channel.poll
        active = @channel.connected? && hd_map_scene?("Scene_Map", target)
        if active && !warping?
          count_map_video(:transfers)
          send_curtain("Scene_Map", target)
        end
        active
      end
      yield
    ensure
      @transferring_hd = false
    end

    def on_freeze
      @channel.poll
      @frozen = true
      if warping?
        @frozen_frame = nil
        @black_transition = true
        return
      end
      scene = $scene&.class&.name
      map_id = $game_map&.map_id || 0
      @menu_transition = native_menu?(scene) || native_menu?(@last_scene)
      @frozen_frame = nil
      @black_transition = @transferring_hd || hd_map_scene?(scene, map_id) ||
                          (!@menu_transition && hd_map_scene?(@last_scene, @last_map_id))
      count_map_video(:freezes, scene, map_id)
      return unless @channel.connected?

      if @black_transition
        send_curtain(scene, map_id)
      elsif !@menu_transition && !RGSSBattleMirror.native?(@channel)
        @frozen_frame = capture
        @channel.send_packet(envelope("freeze").merge(scene: scene, map_id: map_id), [@frozen_frame], urgent: true)
      end
    end

    def before_transition(duration, mask, vague)
      @channel.poll
      scene = $scene&.class&.name
      map_id = $game_map&.map_id || 0
      return if warping?

      count_map_video(:transitions, scene, map_id)
      from_hd_battle_entry = RGSSBattleMirror.native?(@channel) && hd_map_scene?(@last_scene, @last_map_id)
      if hd_map_scene?(scene, map_id) || from_hd_battle_entry || (@black_transition && !@channel.classic)
        @black_transition = true
        send_curtain(scene, map_id)
        return
      end
      return if RGSSBattleMirror.native?(@channel)
      return unless @channel.connected? && @frozen_frame && duration.positive?
      return if @menu_transition && mask.empty?

      # mkxp-z resets brightness before sampling the incoming scene.
      brightness = Graphics.brightness
      begin
        Graphics.brightness = 255
        images = [@frozen_frame, capture]
        images << capture(mask) unless mask.empty?
      ensure
        Graphics.brightness = brightness
      end
      @channel.send_packet(envelope("transition").merge(scene: scene, map_id: map_id, duration: duration, vague: vague.clamp(1, 256)),
                           images, urgent: true)
    end

    def end_transition
      @frozen = false
      @frozen_frame = nil
      @menu_transition = @black_transition = false
      @warp_target = nil if @warp_target && defined?(Scene_Map) && $scene.is_a?(Scene_Map)
    end

    def transfer_started(event_id, command_index)
      @transfer = {
        event_id: event_id, page_index: page_index($game_map.events[event_id]), command_index: command_index,
        from_map: $game_map.map_id, to_map: $game_temp.player_new_map_id,
        x: $game_temp.player_new_x, y: $game_temp.player_new_y, seq: @clock.seq
      }
      request_map(@transfer[:to_map])
    end

    def audio_event(method, arguments)
      channel, operation = method.to_s.split("_")
      case operation
      when "play"
        path = arguments[0].to_s
        @sounds[channel] = { path: path, name: File.basename(path.tr("\\", "/"), ".*"),
                             volume: arguments.fetch(1, 100), pitch: arguments.fetch(2, 100) }
      when "fade"
        if @sounds[channel]
          milliseconds = arguments[0].to_i
          @sounds[channel][:fade_ms] = milliseconds
          @sounds[channel][:until] = Process.clock_gettime(Process::CLOCK_MONOTONIC) + milliseconds / 1000.0
        end
      when "stop"
        @sounds.delete(channel)
      end
    end

    def audio_state
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      @sounds.delete_if { |_, state| state[:until] && state[:until] <= now }
      state = { owner: "mkxp-z" }.merge(@sounds.transform_values { |track| track.reject { |key, _| key == :until } })
      state["bgm"][:position] = Audio.bgm_pos if state["bgm"]
      state["bgs"][:position] = Audio.bgs_pos if state["bgs"]
      # This build of mkxp-z exposes no ME position or natural-completion query.
      state["me"][:state] = "last_play_request" if state["me"]
      state
    end
  end

  module InputHook
    def update(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:input) { RGSSBridge.input_tick } unless RGSSBridge.observer_failed?(:input)
      result
    end

    %i[press? trigger? repeat? release?].each do |operation|
      define_method(operation) do |*args, **kwargs, &block|
        if RGSSBridge.remote? && !RGSSBridge.observer_failed?(:input)
          state = RGSSBridge.guard(:input) { RGSSBridge.key_query(operation, args[0]) }
          return state unless state.nil?
        end
        super(*args, **kwargs, &block)
      end
    end

    %i[dir4 dir8].each do |operation|
      define_method(operation) do |*args, **kwargs, &block|
        if RGSSBridge.remote? && !RGSSBridge.observer_failed?(:input)
          state = RGSSBridge.guard(:input) { RGSSBridge.direction(operation) }
          return state unless state.nil?
        end
        super(*args, **kwargs, &block)
      end
    end
  end

  module GraphicsHook
    def snap_to_bitmap(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard { RGSSBridge.count_map_video(:captures) }
      RGSSBridge.guard(:native_battle) { RGSSBattleMirror.count_capture }
      result
    end

    def update(*args, **kwargs, &block)
      return if RGSSBridge.skip_toast_wait?

      RGSSBridge.guard(:hooks) { RGSSBridge.install_game_hooks } unless RGSSBridge.observer_failed?(:hooks)
      result = super(*args, **kwargs, &block)
      RGSSBridge.on_frame
      result
    end

    def freeze(*args, **kwargs, &block)
      RGSSBridge.guard { RGSSBridge.on_freeze }
      super(*args, **kwargs, &block)
    end

    def transition(*args, **kwargs, &block)
      RGSSBridge.guard(:hooks) { RGSSBridge.install_game_hooks } unless RGSSBridge.observer_failed?(:hooks)
      RGSSBridge.guard { RGSSBridge.before_transition(args.fetch(0, 8), args.fetch(1, ""), args.fetch(2, 40)) }
      # The original XP portal plays a hidden 20-frame transition. Keep
      # mkxp-z's unfreeze and brightness reset, let Godot handle the reveal.
      if args == [20] && kwargs.empty? && RGSSBridge.guard { RGSSBridge.quick_transfer? }
        result = super(0, &block)
        RGSSBridge.finish_portal
        result
      else
        super(*args, **kwargs, &block)
      end
    ensure
      RGSSBridge.guard(unwind: !$!.nil?) { RGSSBridge.end_transition }
    end
  end

  module MapTransferHook
    def transfer_player(*args, **kwargs, &block)
      target = RGSSBridge.guard { $game_temp.player_new_map_id }
      RGSSBridge.with_map_transfer(target) { super(*args, **kwargs, &block) }
    end
  end

  module WindowHook
    def initialize(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard { RGSSBridge.track_window(self) }
      result
    end

    def dispose(*args, **kwargs, &block)
      super(*args, **kwargs, &block)
    ensure
      RGSSBridge.guard(unwind: !$!.nil?) { RGSSBridge.untrack_window(self) }
    end
  end

  module AudioHook
    AUDIO_CALLS.each do |method|
      define_method(method) do |*args, **kwargs, &block|
        result = super(*args, **kwargs, &block)
        RGSSBridge.guard(:audio) { RGSSBridge.audio_event(method, args) } unless RGSSBridge.observer_failed?(:audio)
        result
      end
    end
  end

  module InterpreterHook
    def command_201(*args, **kwargs, &block)
      already_transferring = RGSSBridge.guard { $game_temp.player_transferring }
      index = @index
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard do
        RGSSBridge.transfer_started(@event_id, index) if !already_transferring && $game_temp.player_transferring
      end
      result
    end
  end

  module ToastHook
    LOOT_COMMANDS.each do |command, (kind, label)|
      define_method(command) do |*args, **kwargs, &block|
        change = RGSSBridge.guard(:toast) do
          next unless RGSSBridge.toast_enabled?(command)

          item_id = @parameters[0] unless kind == :gold
          inventory = kind == :gold ? [] : [item_id]
          counter = kind == :gold ? :gold : :"#{kind}_number"
          [counter, inventory, $game_party.public_send(counter, *inventory), item_id]
        end
        return super(*args, **kwargs, &block) unless change

        result, shown = RGSSBridge.with_toast(command) { super(*args, **kwargs, &block) }
        if shown
          RGSSBridge.guard(:toast) do
            counter, inventory, before, item_id = change
            amount = $game_party.public_send(counter, *inventory) - before
            item = { item: $data_items, weapon: $data_weapons, armor: $data_armors }[kind]&.[](item_id)
            name = kind == :gold ? $data_system.words.gold : item&.name
            RGSSBridge.toast(kind, (amount.negative? ? "失去" : "获得") + label, name, item&.icon_name, amount)
          end
        end
        result
      end
    end

    %i[command_315 command_316].each do |command|
      define_method(command) do |*args, **kwargs, &block|
        levels = RGSSBridge.guard(:toast) do
          next unless RGSSBridge.toast_enabled?(command)

          previous = {}
          iterate_actor(@parameters[0]) { |actor| previous[actor] = actor.level }
          previous
        end
        return super(*args, **kwargs, &block) unless levels

        result, shown = RGSSBridge.with_toast(command) { super(*args, **kwargs, &block) }
        if shown
          RGSSBridge.guard(:toast) do
            levels.each do |actor, previous|
              RGSSBridge.toast(:level, "等级提升", actor.name.split("·", 2).first, nil, actor.level - previous) if actor.level > previous
            end
          end
        end
        result
      end
    end
  end

  module DialogueLifecycle
    def update(*args, **kwargs, &block)
      RGSSBridge.with_message_window(self) { super(*args, **kwargs, &block) }
    end

    def terminate_message(*args, **kwargs, &block)
      RGSSBridge.guard(:dialogue) { @rmhd2d_message_ended = true }
      super(*args, **kwargs, &block)
    end
  end

  module FukiHook
    include DialogueLifecycle

    def refresh_create(*args, **kwargs, &block)
      result = RGSSBridge.refresh_message(self) { super(*args, **kwargs, &block) }
      RGSSBridge.guard(:dialogue) { RGSSBridge.fuki_profile(self) } unless RGSSBridge.observer_failed?(:dialogue)
      result
    end
  end

  module MessageHook
    include DialogueLifecycle

    def refresh(*args, **kwargs, &block)
      RGSSBridge.refresh_message(self) { super(*args, **kwargs, &block) }
    end
  end
end

begin
  RGSSBridge.start
rescue StandardError, LoadError => error
  RGSSBridge.bridge_failure(error)
end
