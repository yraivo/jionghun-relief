# frozen_string_literal: true

# Read-only view of the current RGSS scene. The original scene owns all input,
# inventory mutations, equipment previews, save operations and sounds.
module RGSSMenuMirror
  SCENES = {
    "Scene_Menu" => :main, "Scene_Item" => :items, "Scene_Skill" => :skills,
    "Scene_Equip" => :equip, "Scene_Status" => :status, "Scene_Task" => :tasks,
    "Scene_Save" => :save, "Scene_Load" => :load, "Scene_Load2" => :load, "Scene_Shop" => :shop, "Scene_End" => :exit
  }.freeze
  JIONGHUN_SCENES = %w[Scene_Task Scene_Load2].freeze
  STATS = %i[atk pdef mdef str dex agi int].freeze
  EQUIPMENT = %i[weapon armor1 armor2 armor3 armor4].freeze
  VIEWER_WINDOWS = %i[@cg_window @cgbook_window @card_window @cardbook_window].freeze

  module_function

  def native?(channel, scene = $scene&.class&.name)
    channel.connected? && !channel.classic && channel.native_menu? && SCENES.key?(scene) &&
      (channel.jionghun_rules? || !JIONGHUN_SCENES.include?(scene))
  end

  def get(object, name)
    object&.instance_variable_get(:"@#{name}")
  end

  def value(object, name)
    object.public_send(name) if object.respond_to?(name)
  end

  def string(text)
    text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def visible?(object)
    object && !object.disposed? && object.visible
  end

  def active?(window)
    !!(visible?(window) && window.active)
  end

  def asset(bitmap)
    get(bitmap, :rmhd2d_asset)
  end

  def equipment(actor)
    [$data_weapons[actor.weapon_id], *EQUIPMENT.drop(1).map { |slot| $data_armors[actor.public_send(:"#{slot}_id")] }]
  end

  def item_data(item)
    return { name: "—", empty: true } unless item

    {
      id: item.id, name: string(item.name), icon: string(item.icon_name),
      description: string(value(item, :description)), price: value(item, :price),
      sp: value(item, :sp_cost), count: inventory_count(item)
    }
  end

  def inventory_count(item)
    case item
    when RPG::Item then $game_party.item_number(item.id)
    when RPG::Weapon then $game_party.weapon_number(item.id)
    when RPG::Armor then $game_party.armor_number(item.id)
    end
  end

  def actor_data(actor, detailed: false)
    return unless actor

    states = Array(value(actor, :states)).filter_map { |id| $data_states[id]&.name }
    data = {
      id: actor.id, name: string(actor.name), level: actor.level, character: string(actor.character_name),
      hue: actor.character_hue, battler: string(actor.battler_name), battler_hue: actor.battler_hue,
      job: string($data_classes[actor.class_id]&.name), states: states.map { |name| string(name) },
      hp: actor.hp, maxhp: actor.maxhp, sp: actor.sp, maxsp: actor.maxsp,
      exp: value(actor, :now_exp), next_exp: value(actor, :next_exp)
    }
    if detailed
      data[:stats] = STATS.to_h { |stat| [stat, actor.public_send(stat)] }
      data[:equipment] = equipment(actor).map { |item| item_data(item) }
      data[:slots] = EQUIPMENT.map { |slot| string($data_system.words.public_send(slot)) }
    end
    data
  end

  def command(window)
    { index: value(window, :index), active: active?(window),
      rows: Array(get(window, :commands)).map { |label| string(label) } }
  end

  def listing(window, limit: 14)
    index = value(window, :index).to_i
    data = Array(get(window, :data))
    offset = (index.clamp(0, [data.size - 1, 0].max) / limit) * limit
    rows = (data.slice(offset, limit) || []).map do |item|
      row = item_data(item)
      if item && block_given?
        row.merge!(yield item)
      end
      row
    end
    { index: index, active: active?(window), offset: offset, total: data.size, rows: rows }
  end

  def view(scene, channel)
    scene_name = scene.class.name
    return unless native?(channel, scene_name)

    kind = SCENES.fetch(scene_name)
    jionghun_rules = channel.jionghun_rules?
    data = { kind: kind, help: string(get(get(scene, :help_window), :text)) }
    case kind
    when :main
      status = get(scene, :status_window)
      data.merge!(commands: command(get(scene, :command_window)), party: $game_party.actors.map { |actor| actor_data(actor) },
                  actor_index: active?(status) ? status.index : nil,
                  map: string(value($game_map, :map_name) || (jionghun_rules ? $game_map_name : nil)),
                  gold: $game_party.gold, steps: $game_party.steps, seconds: Graphics.frame_count / 40,
                  save_disabled: $game_system.save_disabled)
    when :items
      tabs = get(scene, :itemcommand_window) if jionghun_rules
      window = (jionghun_rules && get(scene, :itemlist_window)) || get(scene, :item_window)
      data.merge!(tabs: command(tabs), list: listing(window) { |item| item_availability(item) },
                  target: target(get(scene, :target_window)))
      if jionghun_rules
        data[:viewer] = viewer(scene)
        data[:lesson] = $game_variables[5] if get(scene, :lesson_window)
      end
    when :skills
      actor = get(scene, :actor)
      list = listing(get(scene, :skill_window)) { |skill| { enabled: skill_enabled?(actor, skill.id, jionghun_rules) } }
      data.merge!(actor: actor_data(actor), target: target(get(scene, :target_window)), list: list)
    when :equip
      slots = get(scene, :right_window)
      preview = get(scene, :left_window)
      data.merge!(actor: actor_data(get(scene, :actor), detailed: true), slot: slots.index,
                  preview: STATS.to_h { |stat| [stat, get(preview, :"new_#{stat}")] },
                  list: listing(get(scene, :item_window), limit: 7))
    when :status
      actor = get(scene, :actor)
      return unless actor

      data.merge!(actor: actor_data(actor, detailed: true), actor_index: get(scene, :actor_index),
                  party_size: $game_party.actors.size, portrait: status_portrait(scene))
    when :tasks
      data.merge!(tasks(scene))
    when :save, :load
      index = get(scene, :file_index).to_i
      windows = Array(get(scene, :savefile_windows))
      data.merge!(index: index, slots: get(scene, :slots).to_i, help: string(get(scene, :help_text)),
                  files: windows.filter_map { |window| save_slot(window) })
    when :shop
      data.merge!(shop(scene, jionghun_rules))
    when :exit
      data.merge!(commands: command(get(scene, :command_window)), can_load: !!get(scene, :continue_enabled))
    end
    data
  end

  def item_availability(item)
    { enabled: item.is_a?(RPG::Item) && $game_party.item_can_use?(item.id) }
  end

  def skill_enabled?(actor, id, jionghun_rules)
    return false unless actor.skill_can_use?(id)
    return true unless jionghun_rules
    return $hisagomaru_sp.to_i >= 5 if id == 16
    return $game_party.actors.size > 1 if id == 43

    true
  end

  def target(window)
    return unless visible?(window)

    { index: window.index, party: $game_party.actors.map { |actor| actor_data(actor) } }
  end

  def save_slot(window)
    return unless visible?(window)

    data = { index: get(window, :file_index), exists: !!get(window, :file_exist) }
    return data unless data[:exists]

    data.merge!(map: string(get(window, :game_map_name)), seconds: get(window, :frame_count).to_i / 40,
                date: get(window, :time_stamp)&.strftime("%Y-%m-%d %H:%M"),
                party: Array(get(window, :characters)).map { |name, hue| { character: string(name), hue: hue } })
    data[:party].zip(save_levels(window)).each { |sprite, actor| sprite.merge!(actor) if actor }
    data
  end

  def save_levels(window)
    # Read the same staged/overlay file as Scene_Load, once per visible slot.
    return get(window, :rmhd2d_save_levels) if window.instance_variable_defined?(:@rmhd2d_save_levels)

    levels = File.open(window.filename, "rb") do |file|
      9.times { Marshal.load(file) }
      party = Marshal.load(file)
      Array(get(party, :actors)).map { |actor| { name: string(actor.name), level: actor.level } }
    end
    window.instance_variable_set(:@rmhd2d_save_levels, levels)
  rescue EOFError, TypeError, ArgumentError, SystemCallError
    window.instance_variable_set(:@rmhd2d_save_levels, [])
  end

  def tasks(scene)
    ids = Array(get($game_party, :current_tasks))
    index = value(get(scene, :task_names_window), :index).to_i
    info = get($game_party, :tasks_info) || {}
    entries = ids.filter_map do |id|
      task = info[id]
      next unless task

      { id: id, name: RGSSBridge.format_text(task.name),
        type: task.briefing[/主线任务|支线任务/] || "任务", status: "进行中" }
    end
    selected = info[ids[index]] if index >= 0 && index < ids.size
    detail = RGSSBridge.format_text(selected&.briefing).gsub(/\\[ip]\[([^\]]+)\]/i, "")
    detail = detail.sub(/\A(?:主线|支线)任务[。.]?\s*/, "")
    { list: entries, index: index, detail: detail, scroll: value(get(scene, :task_info_window), :oy).to_i }
  end

  def shop(scene, jionghun_rules)
    commands = command(get(scene, :command_window))
    buy = get(scene, :buy_window)
    sell = get(scene, :sell_window)
    number = get(scene, :number_window)
    discounted = jionghun_rules && $game_switches[8]
    discount = discounted ? get(scene, :sell_off_rate) || 100 : 100
    list = if visible?(buy)
             listing(buy, limit: 7) do |item|
               price = item.price * discount / 100
               { price: price, enabled: inventory_count(item) < 99 && price <= $game_party.gold &&
                                        (!discounted || $game_variables[5].to_i.positive?) }
             end
           elsif visible?(sell)
             resale = jionghun_rules ? 6 : 5
             listing(sell, limit: 7) { |item| { price: item.price * resale / 10, enabled: item.price.positive? } }
           end
    item = get(get(scene, :status_window), :item) || (visible?(number) && get(scene, :item))
    { commands: commands, list: list, gold: $game_party.gold,
      item: item ? item_data(item) : nil, comparison: item && visible?(get(scene, :status_window)) ? shop_comparison(item) : [],
      number: visible?(number) ? shop_quantity(number, discount) : nil }
  end

  def shop_quantity(window, discount)
    price = get(window, :price) * discount / 100
    { number: get(window, :number), max: get(window, :max), price: price }
  end

  def shop_comparison(item)
    return [] unless item.is_a?(RPG::Weapon) || item.is_a?(RPG::Armor)

    weapon = item.is_a?(RPG::Weapon)
    $game_party.actors.map do |actor|
      current = equipment(actor)[weapon ? 0 : item.kind + 1]
      delta = if actor.equippable?(item)
                fields = %i[pdef mdef str_plus dex_plus agi_plus int_plus]
                total = fields.sum { |field| item.public_send(field) - value(current, field).to_i }
                total += item.atk - (current ? current.atk : actor.level * 2) if weapon
                total
              end
      { actor: string(actor.name), equipped: item_data(current), delta: delta }
    end
  end

  def status_portrait(scene)
    window = get(scene, :status_window)
    layers = get(window&.contents, :rmhd2d_layers) || []
    layers.find { |layer| layer[:path].match?(%r{\AGraphics/(?:Battlers|Pictures|Heads)/}i) }
  end

  def viewer(scene)
    windows = VIEWER_WINDOWS.filter_map { |name| scene.instance_variable_get(name) }.select { |window| visible?(window) }
    sprites = scene.instance_variables.filter_map do |name|
      sprite = scene.instance_variable_get(name)
      next unless defined?(Sprite) && sprite.is_a?(Sprite) && visible?(sprite) && sprite.opacity > 0

      path = asset(sprite.bitmap)
      next unless path&.match?(%r{\AGraphics/(?:Pictures|Battlers|Heads)/}i)

      rect = sprite.src_rect
      { path: path, region: [rect.x, rect.y, rect.width, rect.height] }
    end
    return if windows.empty? && sprites.empty?

    window = windows.first
    layers = get(window&.contents, :rmhd2d_layers) || []
    cg = get(window, :cg)
    cardbook = windows.find { |candidate| candidate.class.name == "Window_Cardbook" }
    thumbnails = if cardbook
                   Array(get(cardbook, :card)).zip(Array(get(cardbook, :data))).map do |bitmap, item|
                     { path: asset(bitmap), count: item ? inventory_count(item) : nil }
                   end
                 else
                   Array(cg).map { |bitmap| { path: asset(bitmap) } }
                 end
    { index: value(cardbook || window, :index), page: $page.to_i + 1,
      layout: window&.class&.name, images: sprites + layers, thumbnails: thumbnails }
  end

  # Record filenames for portraits and artwork created from source assets.
  module BitmapSource
    def initialize(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      if args.first.is_a?(String)
        RGSSBridge.guard do
          path = args.first.tr("\\", "/")
          @rmhd2d_asset = RGSSMenuMirror.string(path) if path.match?(%r{\AGraphics/}i)
        end
      end
      result
    end
  end

  # Only the contents bitmap of an artwork window records drawing operations.
  module BitmapAssets
    def clear(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_menu) { @rmhd2d_layers.clear }
      result
    end

    def blt(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_menu) do
        x, y, source, rect = args
        if (path = RGSSMenuMirror.asset(source))
          opacity = args.fetch(4, 255)
          @rmhd2d_layers << { path: path, region: [rect.x, rect.y, rect.width, rect.height], x: x, y: y, opacity: opacity }
        end
      end
      result
    end
  end

  module ArtworkWindow
    def contents=(*args, **kwargs, &block)
      result = super(*args, **kwargs, &block)
      RGSSBridge.guard(:native_menu) do
        bitmap = args.first
        if bitmap && !RGSSBridge.observer_failed?(:native_menu) && RGSSBridge.install_hook(bitmap.singleton_class, BitmapAssets)
          bitmap.instance_variable_set(:@rmhd2d_layers, [])
        end
      end
      result
    end
  end
end
