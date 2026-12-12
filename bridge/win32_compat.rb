# frozen_string_literal: true

# Compatibility for RGSS1 scripts that expect a 32-bit Windows host. The virtual
# addresses below are offsets into a Ruby String. They are never native pointers.
module RGSSWin32Compat
  FAKE_RGSS_BASE = 0x5000_0000
  FAKE_GDI_BASE = 0x5100_0000
  VIRTUAL_WINDOW = 42
  WINDOW_POINTER_RVA = 0x12b6c4
  MIN_IMAGE_SIZE = 0x1a_0000
  MAX_IMAGE_SIZE = 0x100_0000
  STEAM_LIBRARIES = %w[steam_api steam_api64].freeze
  KERNEL_CALLS = {
    "getmodulehandle" => :module_handle, "getmodulehandlea" => :module_handle,
    "getprocaddress" => :proc_address, "writeprocessmemory" => :process_memory,
    "virtualprotect" => :virtual_protect
  }.freeze

  class << self
    def library_name(value)
      File.basename(value.to_s.tr("\\", "/")).downcase.delete_suffix(".dll")
    end

    def handler(library, function)
      if STEAM_LIBRARIES.include?(library)
        install_steam_hook
        return :unavailable
      end
      return :screenshot if library == "screenshot" && function == "screenshot"
      return KERNEL_CALLS[function] if library == "kernel32"
      return unless library == "user32"

      case function
      when "callwindowproc", "callwindowproca", "callwindowprocw" then :unavailable
      when "sendmessage", "sendmessagea" then :window_message
      end
    end

    def unavailable(*)
      0
    end

    def install_steam_hook
      return if @steam_definition

      # The host constructs its inactive client, then raises before Main.
      # Install at the end of that module so its existing methods retain the client.
      @steam_definition = TracePoint.new(:end) do |event|
        steam = event.self
        next unless steam.is_a?(Module) && steam.name == "SteamAPI" && steam.respond_to?(:init)

        steam.singleton_class.prepend(SteamInit)
        event.disable
      end
      @steam_definition.enable
    end

    def virtual_protect(*)
      1
    end

    def module_handle(name)
      case library_name(name)
      when "rgss103j" then FAKE_RGSS_BASE
      when "gdi32" then FAKE_GDI_BASE
      else 0
      end
    end

    def proc_address(handle, function)
      return 0 unless handle == FAKE_GDI_BASE

      case function
      when "BitBlt" then FAKE_GDI_BASE + 1
      when "StretchBlt" then FAKE_GDI_BASE + 2
      else 0
      end
    end

    def window_message(handle, message, command, _data)
      if handle == VIRTUAL_WINDOW && message == 0x111 && command == 0x9c42 && !Graphics.fullscreen
        Graphics.fullscreen = true
      end
      0
    end

    def process_memory(process, destination, source, length, _written)
      return 0 unless process == -1 && length.is_a?(Integer) && length >= 0

      read = destination.is_a?(String)
      address, buffer = read ? [source, destination] : [destination, source]
      return 0 unless address.is_a?(Integer) && buffer.is_a?(String) && length <= buffer.bytesize

      offset = address - FAKE_RGSS_BASE
      image = virtual_image
      return 0 unless offset >= 0 && offset + length <= image.bytesize

      if read
        return 0 if buffer.frozen?

        buffer.force_encoding(Encoding::BINARY)
        buffer[0, length] = image.byteslice(offset, length)
      else
        image[offset, length] = buffer.byteslice(0, length).b
      end
      1
    end

    def virtual_image
      @image ||= begin
        root = ENV["RMHD2D_GAME_SOURCE"]
        path = File.join(root, "RGSS103J.dll") if root
        image = map_pe(File.binread(path)) if path && File.file?(path)
        image ||= "\0".b * MIN_IMAGE_SIZE

        # The shipped DLL is packed. This slot is a live pointer in RGSS, so
        # supply the fields used by the scripts in zero-initialized scratch space.
        window = image.bytesize
        image << "\0".b * 0x500
        { WINDOW_POINTER_RVA => FAKE_RGSS_BASE + window, window + 8 => VIRTUAL_WINDOW,
          window + 0x134 => FAKE_RGSS_BASE + window + 0x200,
          window + 0x2b4 => FAKE_RGSS_BASE + window + 0x300,
          window + 0x320 => FAKE_RGSS_BASE + window + 0x400 }.each do |offset, value|
          image[offset, 4] = [value].pack("V")
        end
        image
      end
    end

    def map_pe(bytes)
      pe = bytes.byteslice(0x3c, 4)&.unpack1("V")
      return unless bytes.start_with?("MZ") && pe && pe + 24 <= bytes.bytesize && bytes.byteslice(pe, 4) == "PE\0\0"

      section_count = bytes.byteslice(pe + 6, 2).unpack1("v")
      optional_size = bytes.byteslice(pe + 20, 2).unpack1("v")
      section_table = pe + 24 + optional_size
      return unless optional_size >= 64 && section_table + section_count * 40 <= bytes.bytesize

      image_size, headers = bytes.byteslice(pe + 24 + 56, 8).unpack("V2")
      return unless image_size.between?(1, MAX_IMAGE_SIZE) && headers <= [bytes.bytesize, image_size].min

      image = "\0".b * [image_size, MIN_IMAGE_SIZE].max
      image[0, headers] = bytes.byteslice(0, headers)
      section_count.times do |index|
        rva, size, raw = bytes.byteslice(section_table + index * 40 + 12, 12).unpack("V3")
        next if size.zero?
        return if raw + size > bytes.bytesize || rva + size > image_size

        image[rva, size] = bytes.byteslice(raw, size)
      end
      image
    end

    def screenshot(_x, _y, _width, _height, path, _window, _format)
      saved = RGSSSaveOverlay.write_picture(path) do |destination|
        bitmap = Graphics.snap_to_bitmap
        begin
          bitmap.to_file(destination)
        ensure
          bitmap.dispose
        end
      end
      saved ? 1 : 0
    rescue StandardError => error
      RGSSBridge.bridge_failure(error)
      0
    end
  end

  module SteamInit
    def init(*args, **kwargs, &block)
      super(*args, **kwargs, &block)
    rescue RuntimeError => error
      raise unless error.message == "Cannot connect to Steam" && @contents && !@contents.initted?

      nil
    end
  end

  module Bindings
    def initialize(*args, **kwargs, &block)
      @rmhd2d_win32_call = RGSSWin32Compat.handler(RGSSWin32Compat.library_name(args[0]), args[1].to_s.downcase)
      super(*args, **kwargs, &block) unless @rmhd2d_win32_call
    end

    def call(*args, **kwargs, &block)
      return super(*args, **kwargs, &block) unless @rmhd2d_win32_call

      RGSSWin32Compat.public_send(@rmhd2d_win32_call, *args, **kwargs, &block)
    end
  end
end

Win32API.prepend(RGSSWin32Compat::Bindings) if defined?(Win32API)
