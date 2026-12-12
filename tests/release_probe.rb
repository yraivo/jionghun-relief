# Run inside a disposable directory using the shipped Ruby VM.
begin
  $LOAD_PATH.unshift(File.expand_path("Runtime/stdlib"))
  require File.join(ENV.fetch("PROBE_BRIDGE"), "rgss_protocol")
  require File.join(ENV.fetch("PROBE_BRIDGE"), "save_overlay")
  story = ENV.fetch("PROBE_STORY")
  action = ENV.fetch("PROBE_MODE")
  RGSSSaveOverlay.install(story + "/Save", story + "/SavePicture", "source", Dir.pwd)
  names = ["Save/Save1.rxdata", "Save/Battle_Auto_Save.rxdata", "SavePicture/Save1.png"]
  if action == "reopen"
    raise "story lost" unless names.all? { |name| File.binread(name) == "story" }
  elsif action == "demo"
    raise "demo leaked saves" unless names.all? { |name| File.binread(name) == "roam" }
  else
    names.each { |name| File.binwrite(name, "story") }
    protocol = RGSSBridge::Channel.new(0, RGSSBridge::InputEdges.new)
    if action == "unstick"
      protocol.control("v" => 1, "kind" => action, "req_seq" => 1)
    else
      protocol.control("v" => 1, "kind" => "debug", "key" => action, "enabled" => true, "req_seq" => 1)
    end
    raise "did not isolate" unless RGSSSaveOverlay.isolated?
    raise "story visible to roam" if names.any? { |name| File.exist?(name) }
    protocol.control("v" => 1, "kind" => "debug", "key" => action, "enabled" => false, "req_seq" => 2)
    names.each { |name| File.binwrite(name, "roam") }
    raise "failed to isolate writes" unless names.all? { |name| File.binread(name) == "roam" }
    if action == "unstick"
      Audio.bgm_play("Audio/BGM/016-Shock01", 100, 100)
      130.times { Graphics.update }
      Audio.bgm_stop
    end
  end
  File.write("result.txt", "pass")
rescue Exception => error
  File.write("result.txt", error.full_message)
end
