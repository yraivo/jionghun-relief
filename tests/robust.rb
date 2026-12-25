# Executed by tests/robust.py in an empty mkxp-z session.
begin
  $LOAD_PATH.unshift(ENV.fetch("PROBE_STDLIB"))
  require File.join(ENV.fetch("PROBE_BRIDGE"), "rgss_bridge")
  channel = RGSSBridge.instance_variable_get(:@channel)
  File.write(ENV.fetch("RMHD2D_PORT_FILE"), channel.port.to_s)
  errors = []
  slot = "Save/Save1.rxdata"
  battle = "Save/Battle_Auto_Save.rxdata"
  save_data("old", slot)
  old = File.binread(slot)
  begin
    save_data([proc {}], slot)
    raise "expected serialization failure"
  rescue TypeError
    errors << "save_data lost old slot" unless File.binread(slot) == old
  end
  save_data("old", slot)
  begin
    File.open(slot, "wb") do |file|
      Marshal.dump("header", file)
      raise IOError, "interrupted"
    end
  rescue IOError
    errors << "partial block committed" unless File.binread(slot) == old
  end
  # Scene_Save and both battle save paths write multiple objects then explicitly close.
  save_data("old", battle)
  file = File.open(battle, "wb")
  Marshal.dump("header", file)
  file.flush
  errors << "old battle slot overwritten before close" unless File.binread(battle) == old
  Marshal.dump("payload", file)
  file.close
  File.open(battle, "rb") do |io|
    raise "bad battle slot" unless [Marshal.load(io), Marshal.load(io)] == %w[header payload]
  end
  locked = "Save/locked.rxdata"
  begin
    save_data("new", locked)
    errors << "locked save reported success"
  rescue SystemCallError
    # The game must see the failed replacement.
  end
  file = File.open(locked, "wb")
  Marshal.dump("new", file)
  begin
    file.close
    errors << "locked close reported success"
  rescue SystemCallError
    raise "stream still open" unless file.closed?
  end
  errors << "locked slot modified" unless File.binread(locked) == "old"
  errors << "staging files leaked" unless Dir.children("story/Save").size == 3
  save_data("story", slot)
  RGSSSaveOverlay.isolate!
  raise "story visible" if File.exist?(slot)
  save_data("roam", slot)
  raise "roam leaked" unless load_data(slot) == "roam" && File.binread("story/#{slot}") == Marshal.dump("story")
  raise errors.join(", ") unless errors.empty?
  class Scene_Map; end
  $scene = Scene_Map.new
  $game_map = Struct.new(:map_id, :events, :display_x, :display_y, :panorama_name, :panorama_hue).new(1, {}, 0, 0, "", 0)
  $game_player = Struct.new(*RGSSBridge::ACTOR_FIELDS).new(1, 1, 128, 128, 2, 0, 0, "", 0, 255, 0, false, false)
  $game_screen = Struct.new(:tone, :flash_color, :shake, :weather_type, :weather_max, :pictures).new(nil, nil, 0, 0, 0, [nil])
  socket = TCPSocket.new("127.0.0.1", channel.port)

  def frame(socket, name = nil)
    RGSSBridge.on_frame
    raise "no state" unless IO.select([socket], nil, nil, 1)

    sizes = socket.read(8)
    header, body = sizes.unpack("V2")
    json = socket.read(header)
    pixels = socket.read(body)
    File.binwrite(name, sizes + json + pixels) if name
    JSON.parse(json)
  end

  state = frame(socket, "loading.bin")
  150.times do
    sleep 0.01
    state = frame(socket, "fallback.bin")
    break unless state["curtain"]
  end
  raise "permanent curtain" if state["curtain"] || state["frames"].empty?
  raise "unstable fallback" if frame(socket)["curtain"]
  [2, 1].each do |id|
    $game_map.map_id = id
    150.times do
      state = frame(socket)
      raise "flashed classic while loading" unless state["curtain"] && state["frames"].empty?
      break if File.file?("ready-#{id}")
      sleep 0.01
    end
    raise "did not recover map #{id}" unless File.file?("ready-#{id}")
    channel.control("v" => 1, "kind" => "view", "map_id" => id)
    raise "3D not restored" if frame(socket)["classic"]
  end
  # The old connection drops the one packet containing a changed event.
  # Input.update can disconnect and reconnect before the next Graphics.update.
  event = $game_player.dup
  $game_map.events[7] = event
  raise "missing initial event" unless frame(socket)["events"].size == 1
  event.character_name = "changed"
  RGSSBridge.on_frame
  socket.close
  100.times do
    RGSSBridge.input_tick
    break unless channel.connected?
    sleep 0.005
  end
  raise "old peer still connected" if channel.connected?
  socket = TCPSocket.new("127.0.0.1", channel.port)
  socket.puts(JSON.generate(v: 1, kind: "view", map_id: $game_map.map_id))
  100.times do
    RGSSBridge.input_tick
    break if channel.rendered_map == $game_map.map_id
    sleep 0.005
  end
  raise "view was not restored" unless channel.rendered_map == $game_map.map_id
  state = frame(socket)
  unless state["events_full"] && state["events"].first&.fetch("character_name") == "changed"
    raise "lost update on reconnect: #{state.values_at('events_full', 'events')}"
  end
  state = frame(socket)
  raise "deltas did not resume" if state["events_full"] || !state["events"].empty?
  File.write("result.txt", "pass")
rescue Exception => error
  File.write("result.txt", error.full_message)
end
