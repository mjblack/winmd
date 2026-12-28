require "../spec_helper"
require "../../src/winmd"

# Integration spec against the real Windows.Win32.winmd. The fixture is
# looked up from, in order: the WINMD_FIXTURE environment variable, winmd/ in
# this repo (`scripts/fetch-winmd.ps1` puts it there), and winmd/ in the
# parent directory (the sibling `ecma335` checkout). The specs are pending
# when none exists.
module WinMD::Ecma335ImporterSpec
  WINMD_CANDIDATES = [
    ENV["WINMD_FIXTURE"]?,
    ::File.expand_path("../../winmd/Windows.Win32.winmd", __DIR__),
    ::File.expand_path("../../../winmd/Windows.Win32.winmd", __DIR__),
  ].compact
  WINMD_PATH = WINMD_CANDIDATES.find { |path| ::File.exists?(path) } || WINMD_CANDIDATES[-2]

  private def self.load_importer : WinMD::Ecma335Importer
    WinMD.top_level_namespace = "Win32cr"
    WinMD.output_dir = Path.new("win32cr")
    WinMD.data_type_aliases_file = Path.new("examples/overrides/data_type_aliases.json")
    WinMD.fun_exceptions_file = Path.new("examples/overrides/fun_exceptions.json")
    WinMD.dll_exceptions_file = Path.new("examples/overrides/dll_exceptions.json")
    WinMD.init
    WinMD.files.clear
    importer = WinMD::Ecma335Importer.new(Ecma335.parse(WINMD_PATH))
    importer.import.each { |f| WinMD.add_file(f) }
    WinMD.resolve_com_interfaces
    WinMD.resolve_duplicate_symbols
    importer
  end

  private def self.file_for(api : String) : WinMD::File
    WinMD.files.find { |f| f.api == api } || raise "no file for #{api}"
  end

  describe "WinMD::Ecma335Importer" do
    unless ::File.exists?(WINMD_PATH)
      pending "Run scripts/fetch-winmd.ps1 (or set WINMD_FIXTURE) to run the importer integration specs"
      next
    end

    importer = load_importer
    out_dir = Path.new(Dir.tempdir).join("winmd_importer_spec_#{Process.pid}")
    after_all { FileUtils.rm_rf(out_dir) }

    it "produces one file per API namespace, named like win32json" do
      importer.files.size.should be > 300
      importer.files.map(&.api).should contain("System.Threading")
      importer.files.map(&.api).should contain("Foundation")
      importer.files.map(&.api).should_not contain("Foundation.Metadata")
      importer.files.none? { |f| f.api == "Global" }.should be_true
      file_for("System.Threading").namespace.should eq("Win32cr::System::Threading")
    end

    it "imports functions with SetLastError, DllImport and parameters" do
      threading = file_for("System.Threading")
      create_thread = threading.functions.find { |f| f.name == "CreateThread" }.not_nil!
      create_thread.dll_import.should eq("kernel32")
      create_thread.set_last_error.should be_true
      create_thread.params.map(&.name).should eq(["lpThreadAttributes", "dwStackSize", "lpStartAddress", "lpParameter", "dwCreationFlags", "lpThreadId"])
      create_thread.return_type.as(WinMD::Type::ApiRef).name.should eq("HANDLE")
      create_thread.params[2].type.as(WinMD::Type::ApiRef).target_kind.should eq("FunctionPointer")

      # Header-only (FORCEINLINE) and kernel-mode (ntdllk) imports cannot be
      # linked from user mode and must not produce functions or @[Link]s.
      WinMD.files.flat_map(&.functions).map(&.dll_import).should_not contain("forceinline")
      WinMD.files.flat_map(&.functions).map(&.dll_import).should_not contain("ntdllk")
    end

    it "imports enums with numeric members, Flags and integer base" do
      threading = file_for("System.Threading")
      flags = threading.types.compact_map(&.as?(WinMD::Type::Enum)).find { |e| e.name == "THREAD_CREATION_FLAGS" }.not_nil!
      flags.flags.should be_true
      flags.integer_base.should eq("UInt32")
      flags.members.map(&.value).should eq(["0", "4", "65536"])
      flags.members.first.render.should eq("THREAD_CREATE_RUN_IMMEDIATELY = 0_u32")
    end

    it "imports constants including GUIDs, strings, floats and property keys" do
      threading = file_for("System.Threading")
      threading.constants.find { |c| c.name == "INFINITE" }.not_nil!.value.should eq("4294967295_u32")

      com = file_for("System.Com")
      guid = com.constants.find { |c| c.name == "CLSID_GlobalOptions" }.not_nil!
      guid.value.should start_with("LibC::GUID.new(")

      audio = file_for("Media.Audio")
      pkey = audio.constants.find { |c| c.name == "PKEY_AudioEndpoint_FormFactor" }.not_nil!
      pkey.value.should start_with("Win32cr::Foundation::PROPERTYKEY.new(LibC::GUID.new(")

      d3d11 = file_for("Graphics.Direct3D11")
      d3d11.constants.find { |c| c.name == "D3D11_FLOAT32_MAX" }.not_nil!.value.should eq("3.4028235e+38")

      msi = file_for("System.ApplicationInstallationAndServicing")
      msi.constants.find { |c| c.name == "INSTALLPROPERTY_PACKAGENAME" }.not_nil!.value.should eq("\"PackageName\"")
    end

    it "renders constants typed by pointer typedefs as typed pointers" do
      registry = file_for("System.Registry")
      hklm = registry.constants.find { |c| c.name == "HKEY_LOCAL_MACHINE" }.not_nil!
      hklm.value.should eq("Win32cr::System::Registry::HKEY.new(0xffffffff80000002_u64)")

      foundation = file_for("Foundation")
      invalid = foundation.constants.find { |c| c.name == "INVALID_HANDLE_VALUE" }.not_nil!
      invalid.value.should eq("Win32cr::Foundation::HANDLE.new(0xffffffffffffffff_u64)")

      messaging = file_for("UI.WindowsAndMessaging")
      broadcast = messaging.constants.find { |c| c.name == "HWND_BROADCAST" }.not_nil!
      broadcast.value.should eq("Win32cr::Foundation::HWND.new(0xffff_u64)")

      msi = file_for("System.ApplicationInstallationAndServicing")
      msi.constants.find { |c| c.name == "MSIDBOPEN_TRANSACT" }.not_nil!.value.should eq("Win32cr::Foundation::PWSTR.new(0x1_u64)")
    end

    it "imports native typedefs, delegates and COM interfaces" do
      foundation = file_for("Foundation")
      typedefs = foundation.types.compact_map(&.as?(WinMD::Type::NativeTypedef))
      bstr = typedefs.find { |t| t.name == "BSTR" }.not_nil!
      bstr.free_func.should eq("SysFreeString")
      bstr.def_.should be_a(WinMD::Type::PointerTo)
      handle = typedefs.find { |t| t.name == "HANDLE" }.not_nil!
      handle.invalid_handle_value.should eq(-1)

      threading = file_for("System.Threading")
      start_routine = threading.types.compact_map(&.as?(WinMD::Type::FunctionPointer)).find { |t| t.name == "LPTHREAD_START_ROUTINE" }.not_nil!
      start_routine.params.size.should eq(1)
      start_routine.return_type.as(WinMD::Type::Native).name.should eq("UInt32")

      com = file_for("System.Com")
      iunknown = com.find_com_interface("IUnknown").not_nil!
      iunknown.guid.should eq("00000000-0000-0000-c000-000000000046")
      iunknown.methods.map(&.name).should eq(["query_interface", "add_ref", "release"])
      iunknown.interface.should be_nil
      idispatch = com.find_com_interface("IDispatch").not_nil!
      idispatch.interface.as(WinMD::Type::ApiRef).name.should eq("IUnknown")
      idispatch.resolve_methods.size.should eq(7)

      shell = file_for("UI.Shell")
      coclass = shell.types.compact_map(&.as?(WinMD::Type::ComClassID)).find { |c| c.name == "CLSID_FileOpenDialog" }.not_nil!
      coclass.guid.should eq("dc1c5a9c-e88a-4dde-a5a1-60f82a20aef7")
      coclass.render.should contain("CLSID_FileOpenDialog = LibC::GUID.new(")
    end

    it "imports structs and unions with nested types, layout and architectures" do
      kernel = file_for("System.Kernel")
      headers = kernel.types.compact_map(&.as?(WinMD::Type::Struct)).select { |s| s.name == "SLIST_HEADER" }
      headers.size.should be > 1
      headers.all?(&.is_union?).should be_true
      headers.all? { |h| h.architectures.any? }.should be_true
      headers.first.nested_types.size.should be > 0

      foundation = file_for("Foundation")
      point = foundation.types.compact_map(&.as?(WinMD::Type::Struct)).find { |s| s.name == "POINT" }.not_nil!
      point.fields.map(&.name).should eq(["x", "y"])
      point.fields.first.type.as(WinMD::Type::Native).name.should eq("Int32")
    end

    it "forwards functions that Crystal's LibC declares to LibC" do
      WinMD.write_files(out_dir)
      foundation = ::File.read(out_dir.join("src", "win32cr", "foundation.cr"))
      foundation.should contain(%(require "c/handleapi"))
      foundation.should contain(%(require "./libc_bridge.cr"))
      foundation.should contain("def closeHandle(hObject : Win32cr::Foundation::HANDLE) : Win32cr::Foundation::BOOL")
      foundation.should contain("Win32cr::LibCBridge.ret(::LibC.CloseHandle(Win32cr::LibCBridge.arg(hObject, ::LibC::HANDLE)), Win32cr::Foundation::BOOL)")
      foundation.should contain("# Commented out due to being part of LibC (declared in c/handleapi)")
      foundation.should contain("#fun CloseHandle(")
      # Declared by a lib other than LibC in the stdlib.
      foundation.should contain("::LibNTDLL.RtlNtStatusToDosError(")

      memory = ::File.read(out_dir.join("src", "win32cr", "system", "memory.cr"))
      memory.should contain(%(require "c/heapapi"))
      memory.should contain(%(require "./../libc_bridge.cr"))
      memory.should contain("Win32cr::LibCBridge.ret(::LibC.GetProcessHeap, Win32cr::Foundation::HANDLE)")

      ::File.exists?(out_dir.join("src", "win32cr", "libc_bridge.cr")).should be_true
      ::File.read(out_dir.join("src", "win32cr.cr")).should contain(%(require "./win32cr/libc_bridge"))
    end

    it "renders a namespace that the Crystal compiler accepts, including the LibC wrappers" do
      WinMD.write_files(out_dir)
      foundation = out_dir.join("src", "win32cr", "foundation.cr")
      ::File.exists?(foundation).should be_true
      # Methods are only type-checked when called, so call wrappers that
      # forward to LibC with every kind of conversion the bridge performs.
      driver = out_dir.join("driver.cr")
      ::File.write(driver, <<-CR)
        require "./src/win32cr/foundation"
        handle = Pointer(Void).null
        Win32cr::Foundation.closeHandle(handle)
        error : Win32cr::Foundation::WIN32_ERROR = Win32cr::Foundation.getLastError
        status = 0_i32
        Win32cr::Foundation.rtlNtStatusToDosError(status)
        CR
      output = IO::Memory.new
      # winmd_spec.cr points CRYSTAL_PATH at ./src for its own purposes; the
      # child compiler must not inherit that or it cannot find the prelude.
      env = {"CRYSTAL_PATH" => nil}
      status = Process.run("crystal", ["build", "--no-codegen", driver.to_s], env: env, output: output, error: output)
      status.success?.should be_true, output.to_s
    end

    it "renders per-architecture types that compile for x64 and ARM64" do
      WinMD.write_files(out_dir)
      {"x86_64-windows-msvc" => "system/hypervisor", "aarch64-windows-msvc" => "system/com"}.each do |target, path|
        source = out_dir.join("src", "win32cr", "#{path}.cr")
        output = IO::Memory.new
        status = Process.run("crystal", ["build", "--no-codegen", "--target", target, source.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
        status.success?.should be_true, "#{path} for #{target}: #{output}"
      end
    end

    it "renders LibC wrappers that all type-check when called" do
      WinMD.write_files(out_dir)
      calls = 0
      source = String.build do |io|
        WinMD.files.each do |file|
          wrappers = file.functions.select(&.libc_wrapper?)
          next if wrappers.empty?
          io.puts %(require "./#{file.qualified_path.to_posix}")
          wrappers.each do |function|
            args = function.params.map_with_index do |param, i|
              io.puts "arg#{calls}_#{i} = uninitialized #{param.render.split(" : ", 2)[1]}"
              "arg#{calls}_#{i}"
            end
            io.puts "#{file.namespace}.#{function.wrapper_name}(#{args.join(", ")})"
            calls += 1
          end
        end
      end
      calls.should be > 100
      driver = out_dir.join("all_wrappers.cr")
      ::File.write(driver, source)
      output = IO::Memory.new
      status = Process.run("crystal", ["build", "--no-codegen", driver.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
    end

    it "renders interface methods named Clone that compile when called" do
      WinMD.write_files(out_dir)
      driver = out_dir.join("clone.cr")
      ::File.write(driver, <<-CR)
        require "./src/win32cr/system/com"
        stream = uninitialized Win32cr::System::Com::IStream*
        copy = Pointer(Void).null
        stream.value.clone(stream, pointerof(copy))
        CR
      output = IO::Memory.new
      status = Process.run("crystal", ["build", "--no-codegen", driver.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
    end

    it "renders interface methods taking a callback that returns nothing that compile when called" do
      WinMD.write_files(out_dir)
      driver = out_dir.join("callback.cr")
      ::File.write(driver, <<-CR)
        require "./src/win32cr/graphics/direct3_d"
        notifier = uninitialized Win32cr::Graphics::Direct3D::ID3DDestructionNotifier*
        id = 0_u32
        notifier.value.register_destruction_callback(notifier, ->(data : Void*) { }, Pointer(Void).null, pointerof(id))
        CR
      output = IO::Memory.new
      status = Process.run("crystal", ["build", "--no-codegen", driver.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
    end

    it "loads a C symbol another DLL also exports at runtime instead of declaring it twice" do
      WinMD.write_files(out_dir)
      dsound = ::File.read(out_dir.join("src", "win32cr", "media", "audio", "direct_sound.cr"))
      dsound.should contain("fun GetDeviceID(")
      tbs = ::File.read(out_dir.join("src", "win32cr", "system", "tpm_base_services.cr"))
      tbs.should_not match(/^\s*fun GetDeviceID\(/m)
      tbs.should contain(%(Win32cr::LibCBridge.proc("tbs.dll", "GetDeviceID", Proc(UInt8*, UInt32, UInt32*, Win32cr::Foundation::BOOL*, Win32cr::Foundation::HRESULT))))
      tbs.should contain(%(require "./../libc_bridge.cr"))

      driver = out_dir.join("dup_driver.cr")
      ::File.write(driver, <<-CR)
        require "./src/win32cr/media/audio/direct_sound"
        require "./src/win32cr/system/tpm_base_services"
        Win32cr::Media::Audio::DirectSound.getDeviceID(Pointer(LibC::GUID).null, Pointer(LibC::GUID).null)
        size = 0_u32
        Win32cr::System::TpmBaseServices.getDeviceID(Pointer(UInt8).null, 0_u32, pointerof(size), Pointer(Win32cr::Foundation::BOOL).null)
        CR
      output = IO::Memory.new
      status = Process.run("crystal", ["build", "--no-codegen", driver.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
    end
  end
end
