require "../spec_helper"
require "../../src/winmd"

# How functions are reached: loaded at runtime, or linked with the import
# libraries, which can be missing or not named after their DLL.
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

  private def self.struct_ref(name : String)
    {"Kind" => "ApiRef", "Name" => name, "TargetKind" => "Default", "Api" => "System.Test", "Parents" => [] of String}
  end

  private def self.function(name : String, dll : String, return_type = native("UInt32"), params = {} of String => String, entry_point : String? = nil)
    {
      "Name" => name, "EntryPoint" => entry_point, "SetLastError" => false, "DllImport" => dll, "ReturnType" => return_type, "ReturnAttrs" => [] of String,
      "Architectures" => [] of String, "Platform" => nil, "Attrs" => [] of String, "Params" => params(params),
    }
  end

  private def self.function_pointer(name : String, return_type, params)
    {
      "Name" => name, "Architectures" => [] of String, "Platform" => nil, "SetLastError" => false, "Kind" => "FunctionPointer",
      "ReturnType" => return_type, "ReturnAttrs" => [] of String, "Attrs" => [] of String, "Params" => params(params),
    }
  end

  private def self.struct_type(name : String, fields)
    {
      "Name" => name, "Architectures" => [] of String, "Platform" => nil, "Kind" => "Struct", "Size" => 0, "PackingSize" => 0,
      "Fields" => fields.map { |field, type| {"Name" => field, "Type" => native(type), "Attrs" => [] of String} },
      "NestedTypes" => [] of String,
    }
  end

  private def self.override(name : String, type : String, value : String) : WinMD::FunOverride
    WinMD::FunOverride.from_json({
      "name" => name, "namespace" => "Win32cr::System::Test", "type" => "function",
      "rule" => {"description" => "", "type" => type, "value" => value},
    }.to_json)
  end

  # Renders a file with the given libraries configured, and restores the old ones.
  private def self.render(functions, libraries = {} of String => String, types = [] of String, architectures = {} of String => Array(String), overrides = [] of WinMD::FunOverride) : String
    old = {WinMD.dll_libraries, WinMD.dll_architectures}
    WinMD.dll_libraries = WinMD::DllLibraries.from_json(libraries.to_json)
    WinMD.dll_architectures = architectures
    json = {"Constants" => [] of String, "Types" => types, "Functions" => functions, "UnicodeAliases" => [] of String}.to_json
    file = WinMD::File.from_json(json, "System.Test.json")
    file.functions.each { |function| function.apply_overrides(overrides.select { |override| override.name == function.name }) }
    file.render.gsub("\r\n", "\n")
  ensure
    WinMD.dll_libraries, WinMD.dll_architectures = old if old
  end

  # Runs `source` with the generated bridge in place of its require.
  private def self.run(code : String, source : String, flags = [] of String) : {Bool, String}
    path = ::File.tempname("winmd_dll_libraries_spec", ".cr")
    bridge = ECR.render("./src/winmd/ecr/libc_bridge.ecr")
    ::File.write(path, "#{bridge}\n#{code.gsub(/^require [^\n]*libc_bridge[^\n]*$/m, "")}\n#{source}")
    output = IO::Memory.new
    # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
    status = Process.run("crystal", ["run", "--no-color"] + flags + [path], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    {status.success?, output.to_s}
  ensure
    ::File.delete?(path) if path
  end

  describe "import libraries" do
    it "links the import library of a DLL that is named differently" do
      code = render([function("OpenPrinter", "WINSPOOL.DRV"), function("Emulate", "Emulation.dll")],
        {"winspool.drv" => "winspool", "emulation" => "emu"}, architectures: {"emulation" => ["X64"]})
      code.should contain(%(  @[Link("winspool")]\n))
      code.should contain(%({% if flag?(:x86_64) %}\n  @[Link("emu")]\n  {% end %}\n))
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
      code.should contain(%(LibCBridge.call C.Subscribe, "sechost.dll", link: false\n))
      code.should contain(%(LibCBridge.call C.HtmlHelp, "hhctrl.ocx", link: false\n))
      code.should contain(%(LibCBridge.call C.Linked, "common.dll"\n))
      code.should contain("libc_bridge.cr")
    end

    it "chooses the library for single functions" do
      functions = [function("LZClose", "KERNEL32.dll"), function("Hidden", "KERNEL32.dll"), function("Beep", "KERNEL32.dll"), function("Other", "winspool.drv"), function("Router", "winspool.drv")]
      code = render(functions, {"kernel32" => {"LZClose" => "lz32", "Hidden" => nil}, "winspool.drv" => {"*" => "winspool", "Router" => nil}})
      code.scan(/@\[Link\("(\w+)"\)/).map(&.[1]).should eq(["lz32", "kernel32", "winspool"])
      code.scan(/C\.(\w+), "([^"]+)"(, link: false)?/).map { |match| {match[1], match[2], match[3]?.nil?} }.should eq([
        {"LZClose", "kernel32.dll", true}, {"Hidden", "kernel32.dll", false}, {"Beep", "kernel32.dll", true},
        {"Other", "winspool.drv", true}, {"Router", "winspool.drv", false},
      ])
    end

    it "only links a library for an API set that is listed" do
      functions = [function("PathCchAppend", "api-ms-win-core-path-l1-1-0.dll"), function("Beep", "api-ms-win-core-util-l1-1-0.dll"), function("Gone", "ext-ms-win-gone-l1-1-0.dll")]
      code = render(functions, {"api-ms-win-core-path-l1-1-0" => "pathcch", "ext-ms-win-gone-l1-1-0" => nil})
      code.scan(/@\[Link\("([^"]+)"\)/).map(&.[1]).should eq(["pathcch"])
      code.should contain(%(C.Beep, "api-ms-win-core-util-l1-1-0.dll"\n))
      code.should contain("fun Beep")
      code.should contain(%(C.Gone, "ext-ms-win-gone-l1-1-0.dll", link: false\n))
    end

    it "uses the name that the DLL exports" do
      functions = [
        function("EncryptMemory", "advapi32.dll", entry_point: "SystemFunction040"), function("FileIconInit", "shell32.dll", entry_point: "#660"),
        function("GetGlobalCounter", "shlwapi.dll"), function("PrintError", "netsh.dll"),
      ]
      code = render(functions, overrides: [override("GetGlobalCounter", "export_name", "#632"), override("PrintError", "dll", "NetSh.exe")])
      code.should contain(%(C.EncryptMemory, "advapi32.dll", "SystemFunction040"\n))
      code.should contain("fun EncryptMemory = SystemFunction040 :")
      # An import library has names for these.
      code.should contain(%(C.FileIconInit, "shell32.dll", "#660"\n))
      code.should contain("fun FileIconInit :")
      code.should contain(%(C.GetGlobalCounter, "shlwapi.dll", "#632"\n))
      code.should contain(%(C.PrintError, "netsh.exe"\n))
      code.should contain(%(@[Link("netsh.exe")]))
    end

    it "calls functions in the same way loaded and linked" do
      types = [struct_type("Pair", {"quot" => "Int32", "rem" => "Int32"}), struct_type("LongPair", {"quot" => "Int64", "rem" => "Int64"})]
      functions = [
        function("ldiv", "ucrtbase.dll", struct_ref("Pair"), {"a" => native("Int32"), "b" => native("Int32")}),
        function("lldiv", "ucrtbase.dll", struct_ref("LongPair"), {"a" => native("Int64"), "b" => native("Int64")}),
        function("ldexp", "ucrtbase.dll", native("Float64"), {"a" => native("Float64"), "b" => native("Int32")}),
        function("_strrev", "ucrtbase.dll", pointer("UInt8"), {"a" => pointer("UInt8")}),
        function("srand", "ucrtbase.dll", native("Void"), {"seed" => native("UInt32")}),
        function("GetOEMCP", "kernel32.dll"),
        function("Reversed", "ucrtbase.dll", pointer("UInt8"), {"a" => pointer("UInt8")}, entry_point: "_strrev"),
      ]
      code = render(functions, {"ucrtbase" => "ucrt"}, types)
      strrev, reversed = code.scan(/def (\w*(?:[sS]trrev|eversed))\(/).map(&.[1])
      source = <<-CRYSTAL
        # At the top level, where class variables of the module could not be used.
        include Win32cr::System::Test
        pair = ldiv(17, 5)
        long = Win32cr::System::Test.lldiv(-17_i64, 5_i64)
        LibC.SetLastError(1234)
        code_page = getOEMCP
        error = LibC.GetLastError
        text = Bytes[65, 66, 67, 0]
        #{strrev}(text.to_unsafe)
        first = String.new(text.to_unsafe)
        #{reversed}(text.to_unsafe)
        p({pair.quot, pair.rem, long.quot, long.rem, ldexp(0.75, 4), first, String.new(text.to_unsafe), srand(1_u32), code_page > 0, error})
        CRYSTAL
      expected = %({3, 2, -3, -2, 12.0, "CBA", "ABC", nil, true, 1234}\n)
      run(code, source).should eq({true, expected})
      run(code, source, ["-Dwin32cr_link"]).should eq({true, expected})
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
        function("winmd_no_such_function", "ucrtbase.dll"),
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
        # For functions that the metadata does not have.
        puts Win32cr::LibCBridge.proc("ucrtbase.dll", "abs", Proc(Int32, Int32)).call(-3)
        begin
          Win32cr::LibCBridge.proc("ucrtbase.dll", "winmd_no_such_function", Proc(Nil))
        rescue error : RuntimeError
          puts error.message.to_s.partition(':')[0]
        end
        begin
          T.winmdNoSuchFunction
        rescue error : RuntimeError
          puts error.message.to_s.partition(':')[0]
        end
        CRYSTAL
      success.should be_true, output
      output.lines.should eq(["param=777", "handler called", "passing a closure to C is not allowed", "LoadLibraryExW(winmd_no_such_dll.dll)", "3", "GetProcAddress(ucrtbase.dll, winmd_no_such_function)", "GetProcAddress(ucrtbase.dll, winmd_no_such_function)"])
    end
  end
end
