require "../spec_helper"
require "../../src/winmd"

# Import libraries that are missing, or not named after their DLL.
module WinMD::DllLibrariesSpec
  private def self.native(name : String)
    {"Kind" => "Native", "Name" => name}
  end

  private def self.pointer(name : String)
    {"Kind" => "PointerTo", "Child" => native(name)}
  end

  private def self.callback(name : String)
    {"Kind" => "ApiRef", "Name" => name, "TargetKind" => "FunctionPointer", "Api" => "System.Test", "Parents" => [] of String}
  end

  private def self.params(params)
    params.map { |name, type| {"Name" => name, "Type" => type, "Attrs" => [] of String} }
  end

  private def self.function(name : String, dll : String, return_type = native("UInt32"), params = {} of String => String)
    {
      "Name" => name, "SetLastError" => false, "DllImport" => dll, "ReturnType" => return_type, "ReturnAttrs" => [] of String,
      "Architectures" => [] of String, "Platform" => nil, "Attrs" => [] of String, "Params" => params(params),
    }
  end

  private def self.function_pointer(name : String, return_type, params)
    {
      "Name" => name, "Architectures" => [] of String, "Platform" => nil, "SetLastError" => false, "Kind" => "FunctionPointer",
      "ReturnType" => return_type, "ReturnAttrs" => [] of String, "Attrs" => [] of String, "Params" => params(params),
    }
  end

  # Renders a file with the given libraries configured, and restores the old ones.
  private def self.render(functions, libraries, types = [] of String, architectures = {} of String => Array(String)) : String
    old = {WinMD.dll_libraries, WinMD.dll_architectures}
    WinMD.dll_libraries = Hash(String, String?).new.merge(libraries)
    WinMD.dll_architectures = architectures
    json = {"Constants" => [] of String, "Types" => types, "Functions" => functions, "UnicodeAliases" => [] of String}.to_json
    WinMD::File.from_json(json, "System.Test.json").render.gsub("\r\n", "\n")
  ensure
    WinMD.dll_libraries, WinMD.dll_architectures = old if old
  end

  # Runs `source` with the generated bridge in place of its require.
  private def self.run(code : String, source : String) : {Bool, String}
    path = ::File.tempname("winmd_dll_libraries_spec", ".cr")
    bridge = ECR.render("./src/winmd/ecr/libc_bridge.ecr")
    ::File.write(path, "#{bridge}\n#{code.gsub(/^require [^\n]*libc_bridge[^\n]*$/m, "")}\n#{source}")
    output = IO::Memory.new
    # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
    status = Process.run("crystal", ["run", "--no-color", path], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    {status.success?, output.to_s}
  ensure
    ::File.delete?(path) if path
  end

  describe "import libraries" do
    it "links the import library of a DLL that is named differently" do
      code = render([function("OpenPrinter", "WINSPOOL.DRV"), function("Emulate", "Emulation.dll")],
        {"winspool.drv" => "winspool", "emulation" => "emu"}, architectures: {"emulation" => ["X64"]})
      code.should contain(%(  @[Link("winspool")]\n))
      code.should contain(%({% if flag?(:x86_64) %}\n  @[Link("emu")]\n))
      code.scan("@[Link(").size.should eq(2)
      code.should contain("fun OpenPrinter")
    end

    it "links a library that several DLLs share wherever one of them exists" do
      functions = [function("Parse", "parse.dll"), function("Bind", "shared.dll")]
      code = render(functions, {"parse" => "shared"}, architectures: {"parse" => ["X64"]})
      code.scan("@[Link(").size.should eq(1)
      code.should_not contain(%({% if flag?(:x86_64) %}\n  @[Link))

      code = render(functions, {"parse" => "shared"}, architectures: {"parse" => ["X64"], "shared" => ["Arm64"]})
      code.should contain(%({% if flag?(:x86_64) || flag?(:aarch64) %}\n  @[Link("shared")]\n))
    end

    it "loads the functions of a DLL without an import library at runtime" do
      code = render([function("Subscribe", "SecHost.dll"), function("HtmlHelp", "hhctrl.ocx"), function("Linked", "common.dll")],
        {"sechost" => nil, "hhctrl.ocx" => nil})
      code.scan("@[Link(").size.should eq(1)
      code.should contain(%(@[Link("common")]))
      code.should_not contain("fun Subscribe")
      code.should contain(%(LibCBridge.proc("sechost.dll", "Subscribe", Proc(UInt32)).call()))
      code.should contain(%(LibCBridge.proc("hhctrl.ocx", "HtmlHelp", Proc(UInt32)).call()))
      code.should contain("libc_bridge.cr")
    end

    it "passes and returns callbacks of functions loaded at runtime" do
      types = [
        function_pointer("ENUM_TYPES", native("Int32"), {"handle" => pointer("Void"), "type" => pointer("UInt16"), "param" => native("Int64")}),
        function_pointer("PURECALL", native("Void"), {} of String => String),
      ]
      functions = [
        function("EnumResourceTypesW", "kernel32.dll", native("Int32"), {"handle" => pointer("Void"), "callback" => callback("ENUM_TYPES"), "param" => native("Int64")}),
        function("_set_purecall_handler", "ucrtbase.dll", callback("PURECALL"), {"handler" => callback("PURECALL")}),
        function("Missing", "winmd_no_such_dll.dll"),
      ]
      code = render(functions, {"kernel32" => nil, "ucrtbase" => nil, "winmd_no_such_dll" => nil}, types)
      setter = code.match!(/def (\w*[pP]urecall\w*)\(/)[1]
      success, output = run(code, <<-CRYSTAL)
        alias T = Win32cr::System::Test
        module Seen
          class_property param = 0_i64
        end
        kernel32 = LibC.LoadLibraryExW("kernel32.dll".to_utf16, nil, 0)
        T.enumResourceTypesW(kernel32.as(Void*), T::ENUM_TYPES.new { |_, _, param| Seen.param = param; 0 }, 777_i64)
        puts "param=\#{Seen.param}"

        handler = T::PURECALL.new { puts "handler called" }
        T.#{setter}(handler)
        T.#{setter}(handler).call

        local = 0_i64
        begin
          T.enumResourceTypesW(kernel32.as(Void*), T::ENUM_TYPES.new { |_, _, param| local = param; 0 }, 777_i64)
        rescue error : ArgumentError
          puts error.message
        end
        begin
          T.missing
        rescue error : RuntimeError
          puts error.message.to_s.partition(':')[0]
        end
        CRYSTAL
      success.should be_true, output
      output.lines.should eq(["param=777", "handler called", "passing a closure to C is not allowed", "LoadLibraryExW(winmd_no_such_dll.dll)"])
    end
  end
end
