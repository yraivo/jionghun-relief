# frozen_string_literal: true

# Observe the native scene and the presentation calls consumed by Sprite_Battler.
# Sections 092–095 implement phases 1–5. Section 106 only draws HP/SP/EXP
# gauges, so this build has no ATB or cast timer to advance.
module RGSSBattleMirror
  BATTLER_FIELDS = %i[id name battler_name battler_hue screen_x screen_y screen_z hp maxhp sp maxsp
                      hidden blink white_flash].freeze
  ACTOR_FIELDS = %i[character_name level].freeze

  class << self
    def install(channel)
      @channel = channel
      scene = RGSSBridge.install_named_hook(:Scene_Battle, SceneHook)
      sprites = RGSSBridge.install_named_hook(:Sprite_Battler, SpriteHook)
      channel.disable_capability(:native_battle) unless scene && sprites
      RGSSBridge.install_named_hook(:Window_BattleStatus, StatusHook)
      RGSSBridge.install_named_hook(:Window_Help, HelpHook)
      RGSSBridge.install_hook(RGSSBridge::Channel, ControlHook)
    end

    def enter(scene)
      @serial = @serial.to_i + 1
      @scene = scene
      @snapshots = Hash.new(0)
      @native_last_tick = false
      @map_rate = Graphics.frame_rate
      apply_rate
    end

    def leave
      restore_rate
    ensure
      @scene = nil
    end

    def in_scene?
      !@scene.nil?
    end

    def sync_channel_speed(speed)
      return if @channel_speed == speed

      @channel_speed = speed
      apply_rate if @scene
    end

    def battle?
      defined?(Scene_Battle) && $scene.is_a?(Scene_Battle)
    end

    def gameover?
      defined?(Scene_Gameover) && $scene.is_a?(Scene_Gameover) && $game_temp&.in_battle
    end

    def native?(channel)
      channel.connected? && channel.native_battle? && !channel.classic && (battle? || !@scene.nil? || gameover?)
    end

    def native_windows?
      @scene && @channel && native?(@channel)
    end

    def rate=(value)
      @rate_override = value
      apply_rate if @scene
    end

    def apply_rate
      return unless @channel&.connected? && @channel.native_battle?

      configured = @rate_override || Float(ENV.fetch("RMHD2D_BATTLE_SPEED", ""), exception: false)
      channel_rate = @channel_speed ? (40 * @channel_speed).round : 0
      base_rate = [@map_rate.to_i, channel_rate, 50].max
      rate = configured&.finite? ? (configured.clamp(0.5, 3.0) * 40).round : base_rate
      Graphics.frame_rate = rate if Graphics.frame_rate != rate
      @rate_applied = true
    end

    def restore_rate
      return unless @rate_applied

      target = @channel_speed && @channel_speed > 1.0 ? (40 * @channel_speed).round : @map_rate
      Graphics.frame_rate = target
      @rate_applied = false
    end

    def tick(channel, seq)
      @channel = channel
      @seq = seq
      return unless @scene

      if channel.connected? && channel.native_battle?
        apply_rate unless @rate_applied
      else
        restore_rate
      end
      native = native?(channel)
      was_native, @native_last_tick = @native_last_tick, native
      if was_native && !native && (status = ivar(@scene, :status_window)) && !status.disposed?
        refresh_classic_status(status)
      end
    end

    def refresh_classic_status(status)
      refresh = status.method(:refresh)
      refresh = refresh.super_method if refresh.owner == StatusHook
      arity = refresh.arity
      required = arity >= 0 ? arity : (-arity - 1)
      if required == 0
        status.refresh
      elsif required == 1 && $game_party
        (0...$game_party.actors.size).each { |index| status.refresh(index) }
      end
    rescue StandardError => error
      RGSSBridge.bridge_failure(error, :native_battle)
    end

    def count_capture
      return unless @channel&.native_battle? && (@scene || battle?)

      @snapshots ||= Hash.new(0)
      @snapshots[@channel&.classic ? :classic : :native] += 1
    end

    def acknowledge(id)
      return unless id.is_a?(Integer) && id <= @event_id.to_i

      @events&.shift while @events&.first && @events.first[:id] <= id
    end

    def queued_events
      # Chunk the reliable outbox to fit the existing bridge header limit.
      @events&.first(128) || []
    end

    def emit(sprite, kind, **data)
      return unless observing? && sprite.battler

      index = sprite.battler.index
      return if index.nil?

      @event_id = @event_id.to_i + 1
      (@events ||= []) << data.merge(id: @event_id, battle: @serial, tick: @seq.to_i + 1,
                                      kind: kind, side: sprite.battler.is_a?(Game_Actor) ? "actor" : "enemy",
                                      index: index)
    end

    def observing?
      @scene && @channel&.connected? && @channel.native_battle?
    end

    def ivar(object, name)
      object&.instance_variable_get(:"@#{name}")
    end

    def item_data(item)
      RGSSBridge.fields(item, %i[id name icon_name])
    end

    def window(scene, name)
      value = ivar(scene, name)
      value if value && !value.disposed? && value.visible
    end

    def command(value, enabled = nil)
      return unless value

      { index: value.index, active: value.active, commands: ivar(value, :commands), enabled: enabled }
    end

    def drawer(value, actor, skill, help_text)
      return unless value

      jionghun_rules = @channel.jionghun_rules?
      entries = ivar(value, :data).map do |item|
        if skill
          enabled = RGSSMenuMirror.skill_enabled?(actor, item.id, jionghun_rules)
          name = item.name
          name = "#{name}  #{[$hisagomaru_sp.to_i, 5].min * 20}%" if jionghun_rules && item.id == 16
          item_data(item).merge(name: name, cost_or_count: item.sp_cost, enabled: enabled)
        else
          enabled = jionghun_rules ? $game_party.item_can_use?(item.id, actor) : $game_party.item_can_use?(item.id)
          item_data(item).merge(cost_or_count: $game_party.item_number(item.id),
                                enabled: enabled)
        end
      end
      { index: value.index, top_row: value.top_row, active: value.active, entries: entries, help_text: help_text }
    end

    def battlers(entries, sprites, active, level_ups, actor: false)
      entries.map.with_index do |battler, index|
        sprite = sprites.find { |candidate| candidate&.battler.equal?(battler) }
        data = RGSSBridge.fields(battler, BATTLER_FIELDS).merge(
          index: index, exist: battler.exist?, inputable: actor && battler.inputable?,
          hp_percent: battler.maxhp.positive? ? 100 * battler.hp / battler.maxhp : 0,
          atb_ratio: nil, cast_ratio: nil,
          states: ivar(battler, :states).filter_map do |id|
            state = $data_states[id]
            { id: id, name: state.name, icon_name: state.respond_to?(:icon_name) ? state.icon_name : "" } if state
          end,
          opacity: sprite&.opacity || 0, visible: !!(sprite&.visible),
          collapse: ivar(sprite, :_collapse_duration).to_i,
          width: sprite&.bitmap&.width || 0, height: sprite&.bitmap&.height || 0,
          loop_animation_id: ivar(sprite, :state_animation_id).to_i
        )
        if actor
          data.merge!(RGSSBridge.fields(battler, ACTOR_FIELDS), active: battler.equal?(active),
                      level_up: !!level_ups[index])
        end
        data
      end
    end

    def arrow(value, entries)
      return unless value && !value.disposed? && (entry = entries[value.index])

      { index: value.index, name: entry[:name], hp: entry[:hp], maxhp: entry[:maxhp],
        hp_percent: entry[:hp_percent], states: entry[:states] }
    end

    def snapshot
      return unless @channel&.native_battle?

      scene = $scene
      if gameover?
        return { id: @serial, gameover: $data_system.gameover_name,
                 party_command: command(window(scene, :gameover_command_window)) }
      end
      spriteset = ivar(scene, :spriteset)
      return unless spriteset && $game_temp.in_battle

      phase = ivar(scene, :phase)
      active = ivar(scene, :active_battler) if phase == 3
      status = ivar(scene, :status_window)
      actors = battlers($game_party.actors, Array(ivar(spriteset, :actor_sprites) || ivar(spriteset, :battler_sprites)), active,
                       Array(ivar(status, :level_up_flags)), actor: true)
      enemies = battlers($game_troop.enemies, Array(ivar(spriteset, :enemy_sprites)), nil, [])
      help = ivar(window(scene, :help_window), :text).to_s
      result = window(scene, :result_window)
      learned = window(scene, :learned_skill_window)
      {
        id: @serial, troop_id: ivar(scene, :troop_id), phase: phase,
        turn: $game_temp.battle_turn, step: phase == 4 ? ivar(scene, :phase4_step) : nil,
        battleback_name: $game_temp.battleback_name, actors: actors, enemies: enemies,
        screen: { tone: RGSSBridge.rgba($game_screen.tone, :gray),
                  flash: RGSSBridge.rgba($game_screen.flash_color, :alpha),
                  shake: $game_screen.shake, brightness: Graphics.brightness },
        pictures: RGSSBridge.picture_states(51), message: RGSSBridge.message_state,
        timer: $game_system.timer_working ? $game_system.timer : nil,
        party_command: command(window(scene, :party_command_window), [true, $game_temp.battle_can_escape]),
        actor_command: command(window(scene, :actor_command_window)),
        skill_window: drawer(window(scene, :skill_window), active, true, help),
        item_window: drawer(window(scene, :item_window), active, false, help),
        arrow_enemy: arrow(ivar(scene, :enemy_arrow), enemies),
        arrow_actor: arrow(ivar(scene, :actor_arrow), actors), help_text: help,
        result: result && { exp: ivar(result, :exp), gold: ivar(result, :gold),
                            gold_label: $data_system.words.gold, opacity: result.contents_opacity,
                            treasures: ivar(result, :treasures).map { |item| item_data(item) } },
        learned: learned && ivar(scene, :learned_skill), snap_calls: @snapshots
      }
    end
  end

  module ControlHook
    def control(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_battle) do
        message = args.empty? ? kwargs : args[0]
        next unless message.is_a?(Hash) && message["v"] == RGSSBridge::PROTOCOL_VERSION

        case message["kind"]
        when "battle_ack" then RGSSBattleMirror.acknowledge(message["id"])
        when "battle_speed"
          speed = message["multiplier"]
          valid = speed.nil? || (speed.is_a?(Numeric) && speed.finite? && speed.between?(0.5, 3))
          RGSSBattleMirror.rate = speed if native_battle? && valid
        end
      end
      result
    end
  end

  module SceneHook
    def main(*args, **kwargs, &block)
      RGSSBridge.guard(:native_battle) { RGSSBattleMirror.enter(self) }
      super(*args, **kwargs, &block)
    ensure
      RGSSBridge.guard(:native_battle, unwind: !$!.nil?) { RGSSBattleMirror.leave }
    end
  end

  module SpriteHook
    def animation(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_battle) do
        animation, hit = args
        if animation && RGSSBattleMirror.observing?
          RGSSBattleMirror.emit(self, "animation", animation_id: animation.id, hit: hit)
        end
      end
      result
    end

    def damage(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_battle) do
        value, critical = args
        RGSSBattleMirror.emit(self, "damage", value: value, critical: critical) unless value.nil? || value == ""
      end
      result
    end

    %i[whiten collapse escape].each do |method|
      define_method(method) do |*args, **kwargs, &block|
        result = super(*args, **kwargs, &block)
        RGSSBridge.guard(:native_battle) { RGSSBattleMirror.emit(self, method.to_s) }
        result
      end
    end
  end

  module StatusHook
    def refresh(*args, **kwargs, &block)
      return if RGSSBridge.guard(:native_battle) { RGSSBattleMirror.native_windows? }

      super(*args, **kwargs, &block)
    end
  end

  module HelpHook
    def set_enemy(*args, **kwargs, &block)
      actor = args[0]
      mirrored = RGSSBridge.guard(:native_battle) do
        if actor && RGSSBattleMirror.native_windows?
          @text = nil
          self.visible = true
        end
      end
      return mirrored if mirrored

      super(*args, **kwargs, &block)
    end
  end
end
