# frozen_string_literal: true

require "json"
require "socket"
require "zlib"

module RGSSBridge
  PROTOCOL_VERSION = 1
  DIRECTIONS = { "DOWN" => 2, "LEFT" => 4, "RIGHT" => 6, "UP" => 8 }.freeze
  BUTTONS = (DIRECTIONS.keys + %w[A B C X Y Z L R SHIFT CTRL ALT F6 F7 F8 F9]).freeze

  SPEEDS = [1.0, 1.25, 1.5, 1.75, 2.0, 2.25, 2.5].freeze

  class FrameClock
    attr_reader :seq, :epoch

    def initialize
      @seq = 0
      @epoch = 0
      @map_id = 0
    end

    def tick
      @seq += 1
    end

    def observe(scene, map_id, map)
      @epoch += 1 if scene != @scene
      @epoch += 1 if map_id != @map_id
      # RGSS1 save loading unmarshals a new Game_Map, even on the same map ID.
      @epoch += 1 if @map && map && !@map.equal?(map)
      @scene, @map_id, @map = scene, map_id, map
    end
  end

  class InputEdges
    def initialize
      clear
    end

    def clear
      @changes = {}
      @held = {}
      @triggered = {}
      @released = {}
      @repeat_key = nil
      @previous_direction = nil
    end

    def enqueue(button, pressed)
      return unless BUTTONS.include?(button) && (pressed == true || pressed == false)

      queue = (@changes[button] ||= [])
      if queue.size < 16 && (queue.empty? || queue.last != pressed)
        queue << pressed
      end
    end

    def tick
      @triggered.clear
      @released.clear
      @held.transform_values! { |age| age + 1 }
      @changes.delete_if do |key, queue|
        change = queue.shift
        if change && !@held.key?(key)
          @held[key] = 0
          @triggered[key] = true
          @repeat_key = key
        elsif !change && @held.delete(key)
          @released[key] = true
          @repeat_key = nil if @repeat_key == key
        end
        queue.empty?
      end
    end

    def press?(key)
      @held.key?(key)
    end

    def trigger?(key)
      @triggered.key?(key)
    end

    def release?(key)
      @released.key?(key)
    end

    def repeat?(key)
      return false unless key == @repeat_key && @held.key?(key)

      age = @held[key]
      age.zero? || (age >= 15 && (age + 1) % 4 == 0)
    end

    def dir4
      held = DIRECTIONS.keys.select { |key| press?(key) }
      return 0 if held == %w[DOWN UP] || held == %w[LEFT RIGHT]

      if held.include?(@previous_direction) && held.size > 1
        return DIRECTIONS[held.find { |key| key != @previous_direction }]
      end

      @previous_direction = held.first
      DIRECTIONS.fetch(@previous_direction, 0)
    end

    def dir8
      x = (press?("RIGHT") ? 1 : 0) - (press?("LEFT") ? 1 : 0)
      y = (press?("UP") ? 1 : 0) - (press?("DOWN") ? 1 : 0)
      x.zero? && y.zero? ? 0 : 5 + x + y * 3
    end
  end

  class Channel
    DEFAULT_CAPABILITIES = { native_menu: false, native_battle: false, jionghun_rules: false }.freeze
    CAPABILITY_NAMES = DEFAULT_CAPABILITIES.keys.map(&:to_s).freeze
    DEBUG_KEYS = %i[noclip free_roam].freeze

    attr_reader :classic, :rendered_map, :toast_ack, :speed, :debug, :capabilities, :connection_id

    def initialize(port, input)
      @server = TCPServer.new("127.0.0.1", port)
      @connection_id = 0
      @input = input
      @initial_capabilities = initial_capabilities
      @disabled_capabilities = {}
      disconnect
    end

    def port
      @server.local_address.ip_port
    end

    def connected?
      !@peer.nil? && @received_control
    end

    def native_menu?
      @capabilities[:native_menu]
    end

    def native_battle?
      @capabilities[:native_battle]
    end

    def jionghun_rules?
      @capabilities[:jionghun_rules]
    end

    def disable_capability(key)
      return unless DEFAULT_CAPABILITIES.key?(key)

      @disabled_capabilities[key] = false
      @capabilities = @capabilities.merge(key => false).freeze
    end

    def poll
      unless @peer
        peer = @server.accept_nonblock(exception: false)
        return if peer == :wait_readable

        @peer = peer
        @connection_id += 1
        @peer.setsockopt(Socket::IPPROTO_TCP, Socket::TCP_NODELAY, 1)
        @peer.setsockopt(Socket::SOL_SOCKET, Socket::SO_SNDBUF, 512 * 1024)
      end
      loop do
        bytes = @peer.read_nonblock(4096, exception: false)
        break if bytes == :wait_readable
        return disconnect if bytes.nil?

        @incoming << bytes
        while (ending = @incoming.index("\n"))
          line = @incoming.slice!(0, ending + 1)
          control(JSON.parse(line))
        end
        return disconnect if @incoming.bytesize > 8192
      end
      flush
    rescue IOError, SystemCallError, JSON::ParserError
      disconnect
    end

    def control(message)
      return unless message.is_a?(Hash) && message["v"] == PROTOCOL_VERSION

      case message["kind"]
      when "capabilities"
        values = normalize_capabilities(message["capabilities"])
        return unless values

        @capabilities = values.merge(@disabled_capabilities).freeze
        @received_control = true
      when "key"
        @input.enqueue(message["button"], message["pressed"])
      when "clear"
        @input.clear
      when "view"
        @classic = message["classic"] == true
        @rendered_map = message["map_id"].to_i if message["map_id"].is_a?(Integer)
      when "speed"
        scale = message["scale"]
        @speed = scale.to_f if SPEEDS.include?(scale)
      when "toast_ack"
        id = message["id"]
        @toast_ack = id if id.is_a?(Integer) && id > @toast_ack
      when "warp"
        id, x, y = message.values_at("map_id", "x", "y")
        coordinates = if message.key?("x") || message.key?("y")
                        x.is_a?(Integer) && y.is_a?(Integer) && x >= 0 && y >= 0
                      else
                        true
                      end
        @warp = [id, x, y] if id.is_a?(Integer) && id.positive? && coordinates
      when "debug"
        update_debug(message)
      when "unstick"
        seq = message.fetch("req_seq", @debug[:ack_seq] + 1)
        return unless seq.is_a?(Integer) && seq > @debug[:ack_seq]

        RGSSSaveOverlay.isolate!
        @unstick = true
        @debug[:free_roam] = true
        @debug[:ack_seq] = seq
      end
    end

    def take_warp
      warp = @warp
      @warp = nil
      warp
    end

    def take_unstick
      value = @unstick
      @unstick = false
      value
    end

    def writable?
      connected? && @outgoing.empty?
    end

    def self.packet(metadata, images)
      # Two little-endian lengths, a UTF-8 JSON header, then zlib-compressed RGBA frames.
      compressed = images.map { |image| Zlib::Deflate.deflate(image.fetch(:rgba), Zlib::BEST_SPEED) }
      metadata = metadata.merge(
        v: PROTOCOL_VERSION,
        frames: images.zip(compressed).map do |image, bytes|
          [image.fetch(:width), image.fetch(:height), bytes.bytesize]
        end
      )
      header = JSON.generate(metadata).b
      pixels = compressed.join
      [header.bytesize, pixels.bytesize].pack("V2") + header + pixels
    end

    def send_packet(metadata, images = [], urgent: false)
      return unless connected? && (urgent || writable?)

      @outgoing << self.class.packet(metadata, images)
      flush
      # The native transition call blocks RGSS. Give its endpoint packet time
      # to enter the socket before control passes to that call.
      if urgent && connected? && !@outgoing.empty? && IO.select(nil, [@peer], nil, 0.04)
        flush
      end
    rescue IOError, SystemCallError
      disconnect
    end

    private

    def initial_capabilities
      configured = ENV["RMHD2D_CAPABILITIES"]
      normalize_capabilities(JSON.parse(configured)) if configured
    rescue JSON::ParserError
      nil
    end

    def normalize_capabilities(values)
      return unless values.is_a?(Hash)
      return unless values.all? { |key, value| CAPABILITY_NAMES.include?(key) && (value == true || value == false) }

      DEFAULT_CAPABILITIES.to_h { |key, _| [key, values.fetch(key.to_s, false)] }.freeze
    end

    def update_debug(message)
      if message.key?("req_seq") || message.key?("key")
        key = DEBUG_KEYS.find { |flag| message["key"] == flag.to_s }
        enabled, seq = message.values_at("enabled", "req_seq")
        return unless key && (enabled == true || enabled == false) && seq.is_a?(Integer) && seq > @debug[:ack_seq]

        RGSSSaveOverlay.isolate! if enabled
        @debug[key] = enabled
        @debug[:ack_seq] = seq
      else
        DEBUG_KEYS.each do |key|
          value = message[key.to_s]
          RGSSSaveOverlay.isolate! if value == true
          @debug[key] = value if value == true || value == false
        end
      end
    end

    def flush
      return if @outgoing.empty?

      sent = @peer.write_nonblock(@outgoing, exception: false)
      @outgoing.slice!(0, sent) unless sent == :wait_writable
    end

    def disconnect
      @peer&.close
      @peer = nil
      @incoming = "".b
      @outgoing = "".b
      @received_control = !@initial_capabilities.nil?
      @capabilities = (@initial_capabilities || DEFAULT_CAPABILITIES).merge(@disabled_capabilities).freeze
      @classic = false
      @rendered_map = 0
      @toast_ack = 0
      @speed = 1.0
      @warp = nil
      @unstick = false
      @debug = { noclip: false, free_roam: false, ack_seq: 0 }
      @input.clear
    end
  end
end
