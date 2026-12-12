# frozen_string_literal: true

module RGSSBridge
  # The outgoing scene finishes its ordinary main loop and disposes its resources
  # before the new map replaces any globals it might still need during cleanup.
  class WarpScene
    def initialize(target, new_game)
      @target = target
      @new_game = new_game
    end

    def main
      previous_map_id = $game_map&.map_id
      RGSSBridge.execute_warp(@target, @new_game)
    rescue StandardError => error
      RGSSBridge.bridge_failure(error, :warp)
      RGSSBridge.resume_after_warp_failure(@new_game, previous_map_id)
    end
  end

  class << self
    def start_warp(value)
      match = /\A([0-9]+)(?::([0-9]+),([0-9]+))?\z/.match(value.to_s)
      @start_warp = match&.captures&.map { |part| part&.to_i }
      @channel.debug[:free_roam] = true if @start_warp && @channel&.respond_to?(:debug)
    end

    def pure_portal_commands?(list)
      return false unless list

      has_transfer = false
      list.each do |cmd|
        return false if [101, 102, 103, 209, 301, 355].include?(cmd.code)
        has_transfer = true if cmd.code == 201
      end
      has_transfer
    end

    def unstick_live_scene(scene)
      window = scene.instance_variable_get(:@message_window)
      window.__send__(:terminate_message) if window.respond_to?(:terminate_message, true)
      if $game_temp
        %i[message_text= message_proc= choice_proc= forcing_battler= battle_proc=].each do |setter|
          $game_temp.public_send(setter, nil) if $game_temp.respond_to?(setter)
        end
        $game_temp.choice_max = 0 if $game_temp.respond_to?(:choice_max=)
        $game_temp.message_window_showing = false if $game_temp.respond_to?(:message_window_showing=)
        $game_temp.battle_calling = false if $game_temp.respond_to?(:battle_calling=)
      end
      clear_warp_interpreter($game_system&.map_interpreter)
      $game_map&.events&.each_value { |ev| ev.unlock if ev.respond_to?(:unlock) }
      cancel_warp_move_route($game_player)
    end

    def install_warp_hooks
      Object.constants.grep(/\AScene_/).each do |name|
        scene = Object.const_get(name)
        install_hook(scene, WarpSceneUpdate) if scene.is_a?(Class) && scene.instance_methods(false).include?(:update)
      end
      install_named_hook(:Game_Player, WarpPlayer)
      install_named_hook(:Game_Map, RoamMap)
      install_named_hook(:Game_Event, RoamEvent)
      install_named_hook(:Game_CommonEvent, RoamCommonEvent)
      install_named_hook(:Interpreter, RoamInterpreter)
    end

    def warping?
      !!(@start_warp || @warp_target)
    end

    def warp_setup?
      @warp_setting_up
    end

    def noclip?
      !observer_failed?(:roam) && @channel.debug[:noclip]
    end

    def free_roam?
      !observer_failed?(:roam) && @channel.debug[:free_roam]
    end

    def scene_warp_requested?(scene)
      return false unless scene.equal?($scene) && $data_system

      guard(:roam) do
        unstick = @channel.respond_to?(:take_unstick) && @channel.take_unstick
        unstick_live_scene(scene) if unstick || (free_roam? && !@debug_free_roam)
      end unless observer_failed?(:roam)
      @debug_free_roam = free_roam?
      return false if observer_failed?(:warp)

      target = @start_warp || @channel.take_warp
      @start_warp = nil
      return false unless target && target[0].positive?
      return false unless File.file?(format("Data/Map%03d.rxdata", target[0]))

      RGSSSaveOverlay.isolate!
      request_map(target[0], explicit: true)
      @keys.clear
      @warp_target = target[0]
      send_curtain("Scene_Map", @warp_target, warp: true)
      @clock.observe(WarpScene, $game_map&.map_id || 0, $game_map)
      $scene = WarpScene.new(target, !$game_party || scene.is_a?(Scene_Title))
      true
    rescue StandardError => error
      bridge_failure(error, :warp)
      @start_warp = @warp_target = nil
      false
    end

    def initialize_warp_game
      Graphics.frame_count = 0
      $game_temp = Game_Temp.new
      $game_system = Game_System.new
      $game_switches = Game_Switches.new
      $game_variables = Game_Variables.new
      $game_self_switches = Game_SelfSwitches.new
      $game_screen = Game_Screen.new
      $game_actors = Game_Actors.new
      $game_party = Game_Party.new
      $game_troop = Game_Troop.new
      $game_map = Game_Map.new
      $game_player = Game_Player.new
      $game_party.setup_starting_members
      $game_party.actors.each { |actor| actor.recover_all if actor.respond_to?(:recover_all) }
      if defined?(Scene_Title)
        initializer = %i[reset_varialbes reset_variables].find do |name|
          Scene_Title.method_defined?(name) || Scene_Title.private_method_defined?(name)
        end
        Scene_Title.allocate.__send__(initializer) if initializer
      end
      true
    rescue StandardError => error
      bridge_failure(error, :warp)
      false
    end

    def resume_after_warp_failure(new_game, previous_map_id = nil)
      @warp_target = nil
      end_transition
      map_intact = !new_game && previous_map_id.to_i.positive? && $game_map&.map_id == previous_map_id
      $scene = map_intact ? Scene_Map.new : Scene_Title.new
    end

    def cancel_warp_move_route(player)
      return unless player&.instance_variable_get(:@move_route_forcing)

      player.instance_variable_set(:@move_route, player.instance_variable_get(:@original_move_route))
      player.instance_variable_set(:@move_route_index, player.instance_variable_get(:@original_move_route_index))
      player.instance_variable_set(:@original_move_route, nil)
      player.instance_variable_set(:@move_route_forcing, false)
    end

    def clear_warp_interpreter(interpreter)
      return unless interpreter

      interpreter.__send__(:clear) if interpreter.respond_to?(:clear, true)
      # This game's Interpreter#clear resets waits but keeps the running list.
      # A manual warp must not resume the old cutscene on the next map.
      interpreter.instance_variable_set(:@list, nil)
      interpreter.instance_variable_set(:@child_interpreter, nil)
      interpreter.instance_variable_set(:@index, 0)
    end

    def clear_warp_state
      {
        message_text: nil, message_proc: nil, choice_max: 0, choice_proc: nil,
        message_window_showing: false, player_transferring: false, battle_calling: false,
        common_event_id: 0, transition_processing: false, in_battle: false, battle_abort: false,
        battle_proc: nil, forcing_battler: nil, menu_calling: false, gameover: false
      }.each do |key, value|
        setter = :"#{key}="
        $game_temp.public_send(setter, value) if $game_temp.respond_to?(setter)
      end
      clear_warp_interpreter($game_system.map_interpreter)
      clear_warp_interpreter($game_system.battle_interpreter) if $game_system.respond_to?(:battle_interpreter)
      @transfer = nil
    end

    def execute_warp(target, new_game)
      id, x, y = target
      if new_game
        return resume_after_warp_failure(true) unless initialize_warp_game

        Audio.bgm_stop
      elsif $game_temp.in_battle
        $game_system.bgm_play($game_temp.map_bgm)
        $game_party.clear_actions
        $game_party.actors.each(&:remove_states_battle)
        $game_troop.enemies.clear
      end
      Audio.me_stop
      clear_warp_state
      with_map_transfer(id) do
        @warp_setting_up = true
        begin
          $game_map.setup(id)
        ensure
          @warp_setting_up = false
        end
        x, y = warp_landing($game_map) unless x && y && $game_map.valid?(x, y)
        cancel_warp_move_route($game_player)
        $game_player.moveto(x, y)
        $game_player.refresh if new_game
        $game_player.straighten
        $game_map.autoplay
        $game_map.update
        $scene = Scene_Map.new
      end
    end

    def warp_landing(map)
      center_x, center_y = map.width / 2, map.height / 2
      blocked = map.events.values.each_with_object({}) do |event, cells|
        portal = [1, 2, 3, 4].include?(event.trigger) && event.list&.any? { |command| command.code == 201 }
        cells[[event.x, event.y]] = true if !event.through || portal
      end
      fallback = nil
      [map.width, map.height].max.times do |radius|
        left, right = center_x - radius, center_x + radius
        top, bottom = center_y - radius, center_y + radius
        horizontal = [top, bottom].uniq.flat_map { |y| (left..right).map { |x| [x, y] } }
        vertical = [left, right].uniq.flat_map { |x| (top + 1...bottom).map { |y| [x, y] } }
        (horizontal + vertical).each do |x, y|
          next unless map.valid?(x, y) && !blocked[[x, y]] && map.passable?(x, y, 0)

          return [x, y] if map.data[x, y, 0].to_i.positive?

          fallback ||= [x, y]
        end
      end
      fallback || [center_x, center_y]
    end
  end

  module WarpSceneUpdate
    def update(*args, **kwargs, &block)
      return if RGSSBridge.scene_warp_requested?(self)

      super(*args, **kwargs, &block)
    end
  end

  module WarpPlayer
    def passable?(*args, **kwargs, &block)
      if equal?($game_player) && RGSSBridge.noclip?
        allowed = RGSSBridge.guard(:roam) do
          x, y, direction = args
          dx = (direction == 6 ? 1 : direction == 4 ? -1 : 0)
          dy = (direction == 2 ? 1 : direction == 8 ? -1 : 0)
          $game_map.valid?(x, y) && $game_map.valid?(x + dx, y + dy)
        end
        return allowed unless allowed.nil?
      end

      super(*args, **kwargs, &block)
    end
  end

  module RoamMap
    def encounter_list(*args, **kwargs, &block)
      RGSSBridge.free_roam? ? [] : super(*args, **kwargs, &block)
    end
  end

  module RoamEvent
    def start(*args, **kwargs, &block)
      blocked = RGSSBridge.guard(:roam) do
        RGSSBridge.free_roam? &&
          (@trigger == 3 || ([1, 2].include?(@trigger) && !RGSSBridge.pure_portal_commands?(@list)))
      end
      super(*args, **kwargs, &block) unless blocked
    end

    def check_event_trigger_auto(*args, **kwargs, &block)
      super(*args, **kwargs, &block) unless RGSSBridge.warp_setup?
    end

    def update(*args, **kwargs, &block)
      return super(*args, **kwargs, &block) unless @trigger == 4 && RGSSBridge.free_roam?

      interpreter, @interpreter = @interpreter, nil
      begin
        super(*args, **kwargs, &block)
      ensure
        @interpreter = interpreter
      end
    end
  end

  module RoamCommonEvent
    def update(*args, **kwargs, &block)
      super(*args, **kwargs, &block) unless RGSSBridge.free_roam?
    end
  end

  module RoamInterpreter
    def setup_starting_event(*args, **kwargs, &block)
      return super(*args, **kwargs, &block) unless RGSSBridge.free_roam?

      RGSSBridge.guard(:roam) do
        $game_map.refresh if $game_map.need_refresh
        if $game_temp.common_event_id.positive?
          $game_temp.common_event_id = 0
          next
        end
        event = $game_map.events.values.find do |candidate|
          next false unless candidate.starting

          candidate.trigger == 0 || ([1, 2].include?(candidate.trigger) && RGSSBridge.pure_portal_commands?(candidate.list))
        end
        if event
          event.clear_starting
          event.lock
          setup(event.list, event.id)
        end
      end
    end
  end
end
