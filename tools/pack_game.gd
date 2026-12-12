extends SceneTree

# Pack only the renderer. Game data, Python and mkxp-z stay outside the PCK.
func _initialize() -> void:
	var files := PCKPacker.new()
	var destination := OS.get_cmdline_user_args()[0]
	var notice := FileAccess.open(destination.get_base_dir() + "/LICENSE.Godot.txt", FileAccess.WRITE)
	if notice == null:
		quit(1)
		return
	notice.store_string(Engine.get_license_text() + "\n")
	for component in Engine.get_copyright_info():
		notice.store_string(str(component) + "\n")
	for license_name in Engine.get_license_info():
		notice.store_string(str(license_name) + "\n" + Engine.get_license_info()[license_name] + "\n")
	notice.close()
	if files.pck_start(destination) != OK:
		quit(1)
		return
	var cache := ConfigFile.new()
	cache.set_value("", "list", ProjectSettings.get_global_class_list())
	var path := OS.get_cmdline_user_args()[1]
	if cache.save(path) != OK or files.add_file("res://.godot/global_script_class_cache.cfg", path) != OK:
		quit(1)
		return
	var names := DirAccess.get_files_at("res://")
	names.sort()
	for name in names:
		if name.get_extension() not in ["godot", "gd", "gdshader", "gdshaderinc", "tscn"]:
			continue
		if files.add_file("res://" + name, ProjectSettings.globalize_path("res://" + name)) != OK:
			quit(1)
			return
	quit(0 if files.flush() == OK else 1)
