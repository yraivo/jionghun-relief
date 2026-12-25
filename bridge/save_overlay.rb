# frozen_string_literal: true

require "digest"
require "json"
require "fileutils"
require "tempfile"

module RGSSSaveOverlay
  class << self
    def install(overlay, picture_overlay, source_game, working_game)
      @source_game = File.realpath(source_game)
      @slots = JSON.parse(ENV.fetch("RMHD2D_INHERITED_SLOTS", "{}")).freeze
      @working_game = File.realpath(working_game)
      @overlays = { "Save" => File.realpath(overlay), "SavePicture" => File.realpath(picture_overlay) }
      @roam = {
        "Save" => File.realpath(ENV.fetch("RMHD2D_ROAM_SAVE_DIR")),
        "SavePicture" => File.realpath(ENV.fetch("RMHD2D_ROAM_PICTURE_DIR"))
      }
      isolate! if ENV["RMHD2D_START_WARP"]
      @save_roots = @overlays.keys.flat_map do |name|
        [@source_game, @working_game].map { |root| [File.join(root, name).downcase, name] }
      end
      @native_open = File.method(:open)
      @native_file = File.method(:file?)
      @native_exists = File.method(:exist?)
      File.singleton_class.prepend(FilePaths)
      FileTest.singleton_class.prepend(FileQueries)
      IO.singleton_class.prepend(IOPaths)
      Kernel.prepend(DataPaths)
      Kernel.singleton_class.prepend(DataPaths)
      Bitmap.prepend(BitmapPaths) if defined?(Bitmap) && defined?(System) && System.respond_to?(:reload_cache)
    end

    # Never return to the story overlay after a debug action. The current
    # interpreter and event switches may already have been changed.
    def isolate!
      return if @overlays.equal?(@roam)

      @slots = {}.freeze
      @overlays = @roam
    end

    def isolated?
      @overlays.equal?(@roam)
    end

    def absolute(path)
      path = path.to_path if path.respond_to?(:to_path)
      path = String.try_convert(path)
      File.expand_path(path.tr("\\", "/")) if path
    end

    def save_relative(path)
      expanded = absolute(path)
      return unless expanded

      key = expanded.downcase
      @save_roots.each do |root, name|
        return [name, ""] if key == root
        return [name, expanded[root.length + 1..]] if key.start_with?(root + "/")
      end
      nil
    end

    def read_path(path)
      name, relative = save_relative(path)
      return path unless name

      overlay = @overlays.fetch(name)
      local = relative.empty? ? overlay : File.join(overlay, relative)
      return local if isolated? || @native_exists.call(local) || deleted?(overlay, relative)

      inherited_path(name, relative)
    end

    def inherited_path(name, relative)
      return File.join(@overlays.fetch(name), relative) if isolated?

      slot = @slots[relative.downcase] if name == "Save"
      return slot if slot && @native_file.call(slot)

      File.join(@source_game, name, relative)
    end

    def write_path(path, preserve: false, exclusive: false)
      name, relative = save_relative(path)
      unless name
        expanded = absolute(path)&.downcase
        if expanded && (expanded == @source_game.downcase || expanded.start_with?(@source_game.downcase + "/"))
          raise Errno::EACCES, path.to_s
        end
        return path
      end

      overlay = @overlays.fetch(name)
      destination = relative.empty? ? overlay : File.join(overlay, relative)
      validate_overlay(overlay, destination)
      FileUtils.mkdir_p(File.dirname(destination)) unless relative.empty?
      original = inherited_path(name, relative)
      visible_original = (preserve || exclusive) && @native_exists.call(original) && !deleted?(overlay, relative)
      raise Errno::EEXIST, path.to_s if exclusive && visible_original

      if preserve && visible_original && !@native_exists.call(destination) && @native_file.call(original)
        begin
          File.open(destination, File::WRONLY | File::CREAT | File::EXCL | File::BINARY) do |copy|
            @native_open.call(original, "rb") { |source| IO.copy_stream(source, copy) }
          end
        rescue Errno::EEXIST
          # Another writer already copied this save into the overlay.
        end
      end
      destination
    end

    def validate_overlay(overlay, destination)
      current = destination
      loop do
        if File.symlink?(current) || (@native_exists.call(current) && File.realpath(current).downcase != current.downcase)
          raise Errno::EACCES, current
        end
        break if current == overlay

        current = File.dirname(current)
      end
      if @native_file.call(destination) && File.stat(destination).nlink > 1
        raise Errno::EACCES, destination
      end
    end

    def deletion_marker(overlay, relative)
      File.join(overlay, ".rmhd2d_deleted", Digest::SHA256.hexdigest(relative.downcase))
    end

    def deleted?(overlay, relative)
      @native_file.call(deletion_marker(overlay, relative))
    end

    def hide_original(path)
      name, relative = save_relative(path)
      return if isolated? || !name || relative.empty? || !@native_file.call(inherited_path(name, relative))

      overlay = @overlays.fetch(name)
      marker = deletion_marker(overlay, relative)
      validate_overlay(overlay, marker)
      FileUtils.mkdir_p(File.dirname(marker))
      @native_open.call(marker, "ab") {}
      true
    end

    def open_save(destination)
      directory = File.dirname(destination)
      unless block_given?
        # Scene_Save and battle autosaves close the stream after several dumps.
        file = Tempfile.create("save-", directory, binmode: true)
        file.extend(SaveStream)
        file.destination = destination
        return file
      end

      Tempfile.create("save-", directory, binmode: true) do |stage|
        result = yield stage
        stage.close
        File.rename(stage.path, destination)
        result
      end
    end

    def write_picture(path)
      return unless save_relative(path)&.first == "SavePicture"
      extension = File.extname(path).downcase
      return unless %w[.png .bmp .jpg .jpeg].include?(extension)

      destination = write_path(path)
      Tempfile.create(["thumbnail-", extension], File.dirname(destination)) do |stage|
        stage.close
        yield stage.path
        return false unless File.size(stage.path).positive?

        File.rename(stage.path, destination)
      end
      true
    end

    def bitmap_path(path)
      # Native Bitmap loads from the game's PhysFS mount. Use one private staging
      # file for each format, including images created after the path cache built.
      return path unless path.is_a?(String) && save_relative(path)&.first == "SavePicture"

      names = File.extname(path).empty? ? [path + ".png", path + ".jpg", path + ".bmp"] : [path]
      image = names.map { |name| read_path(name) }.find { |name| @native_file.call(name) }
      return path unless image

      extension = File.extname(image).downcase
      return path unless %w[.png .bmp .jpg .jpeg].include?(extension)

      target = "Runtime/rmhd2d-save-picture#{extension}"
      staged = File.join(@working_game, target)
      validate_overlay(@working_game, staged)
      new_image = !@native_exists.call(staged)
      FileUtils.cp(image, staged)
      System.reload_cache if new_image
      target
    end

    def open_path(path, mode, flags = 0)
      write_flags = File::WRONLY | File::RDWR | File::CREAT | File::TRUNC | File::APPEND
      if mode.is_a?(Integer)
        flags |= mode
        return read_path(path) if (flags & write_flags).zero?

        return write_path(path, preserve: (flags & File::TRUNC).zero?, exclusive: (flags & File::EXCL) != 0)
      end
      mode = (mode || "r").split(":", 2).first
      return read_path(path) unless mode.start_with?("w", "a") || mode.include?("+") || (flags & write_flags) != 0

      write_path(path, preserve: !mode.start_with?("w") && (flags & File::TRUNC).zero?,
                 exclusive: mode.include?("x") || (flags & File::EXCL) != 0)
    end
  end

  module SaveStream
    attr_writer :destination

    def close
      return if closed?

      begin
        super
        File.rename(path, @destination)
      rescue StandardError
        File.unlink(path) if File.exist?(path)
        raise
      end
      nil
    end
  end

  module FileQueries
    %i[exist? file? directory? readable? readable_real? size size? zero?].each do |operation|
      define_method(operation) do |path|
        super(RGSSSaveOverlay.read_path(path))
      end
    end

    def exists?(path)
      exist?(path)
    end
  end

  module IOPaths
    def sysopen(path, mode = "r", *args)
      super(RGSSSaveOverlay.open_path(path, mode), mode, *args)
    end

    %i[read binread foreach readlines].each do |operation|
      define_method(operation) do |path, *args, **options, &block|
        super(RGSSSaveOverlay.open_path(path, options[:mode], options.fetch(:flags, 0)),
              *args, **options, &block)
      end
    end

    %i[write binwrite].each do |operation|
      define_method(operation) do |path, bytes, *args, **options|
        mode = options.fetch(:mode, args.empty? ? "w" : "r+")
        destination = RGSSSaveOverlay.open_path(path, mode, options.fetch(:flags, 0) | File::WRONLY)
        super(destination, bytes, *args, **options)
      end
    end
  end

  module FilePaths
    include FileQueries

    %i[open new].each do |operation|
      define_method(operation) do |path, *args, **options, &block|
        destination = RGSSSaveOverlay.open_path(path, args.first || options[:mode], options.fetch(:flags, 0))
        if operation == :open && args == ["wb"] && options.empty? && RGSSSaveOverlay.save_relative(path)&.first == "Save"
          return RGSSSaveOverlay.open_save(destination, &block)
        end
        super(destination, *args, **options, &block)
      end
    end

    %i[stat lstat mtime atime ctime birthtime].each do |operation|
      define_method(operation) do |path, *args, **options, &block|
        super(RGSSSaveOverlay.read_path(path), *args, **options, &block)
      end
    end

    %i[delete unlink].each do |operation|
      define_method(operation) do |*paths|
        paths.each do |path|
          local = RGSSSaveOverlay.write_path(path)
          inherited = local != path && File.file?(path)
          hidden = inherited && RGSSSaveOverlay.hide_original(path)
          super(local) unless hidden && !File.exist?(local)
        end
        paths.size
      end
    end

    def rename(from, to)
      source = RGSSSaveOverlay.write_path(from, preserve: true)
      destination = RGSSSaveOverlay.write_path(to)
      result = super(source, destination)
      RGSSSaveOverlay.hide_original(from) unless source.to_s.casecmp?(destination.to_s)
      result
    end

    def truncate(path, length)
      super(RGSSSaveOverlay.write_path(path, preserve: true), length)
    end

    %i[chmod lchmod utime lutime].each do |operation|
      arity = operation.to_s.end_with?("time") ? 2 : 1
      define_method(operation) do |*args|
        super(*args.first(arity), *args.drop(arity).map { |path| RGSSSaveOverlay.write_path(path, preserve: true) })
      end
    end

    %i[chown lchown].each do |operation|
      define_method(operation) do |owner, group, *paths|
        super(owner, group, *paths.map { |path| RGSSSaveOverlay.write_path(path, preserve: true) })
      end
    end
  end

  module BitmapPaths
    def initialize(*args, **kwargs, &block)
      args[0] = RGSSSaveOverlay.bitmap_path(args[0]) if args.size == 1
      super(*args, **kwargs, &block)
    end
  end

  module DataPaths
    def load_data(path)
      return super unless RGSSSaveOverlay.save_relative(path)

      File.open(path, "rb") { |file| Marshal.load(file) }
    end

    def save_data(object, path)
      return super unless RGSSSaveOverlay.save_relative(path)

      File.open(path, "wb") { |file| Marshal.dump(object, file) }
    end
  end
end
