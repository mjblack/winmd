require "../spec_helper"
require "../../src/winmd"

# Where the metadata does not say that something only exists, or looks
# different, on some architectures, config files can.
module WinMD::ArchitectureOverridesSpec
  X64   = "x86_64-windows-msvc"
  ARM64 = "aarch64-windows-msvc"

  private def self.native(name : String)
    {"Kind" => "Native", "Name" => name}
  end

  private def self.ref(name : String)
    {"Kind" => "ApiRef", "Name" => name, "TargetKind" => "Default", "Api" => "System.Hypervisor", "Parents" => [] of String}
  end

  private def self.type(kind : String, name : String, fields, nested = [] of String, architectures = [] of String)
    {
      "Name" => name, "Architectures" => architectures, "Platform" => nil, "Kind" => kind, "Size" => 0, "PackingSize" => 0,
      "Fields" => fields.map { |field, type| {"Name" => field, "Type" => type, "Attrs" => [] of String} },
      "NestedTypes" => nested, "Comment" => nil,
    }
  end

  private def self.function(name : String, dll : String)
    {
      "Name" => name, "SetLastError" => false, "DllImport" => dll, "ReturnType" => native("UInt32"), "ReturnAttrs" => [] of String,
      "Architectures" => [] of String, "Platform" => nil, "Attrs" => [] of String, "Params" => [] of String,
    }
  end

  private def self.override(name : String, type : String, rule)
    WinMD::FunOverride.from_json({
      "name" => name, "namespace" => "Win32cr::System::Hypervisor", "type" => type,
      "rule" => {"description" => "", "architectures" => ["Arm64"]}.merge(rule),
    }.to_json)
  end

  # Renders a file with the given overrides in place, and restores the old ones.
  private def self.render(types = [] of String, functions = [] of String, overrides = [] of WinMD::FunOverride, dlls = {} of String => Array(String)) : String
    old = WinMD.dll_architectures
    WinMD.dll_architectures = dlls
    overrides.each { |o| WinMD::FunOverride.add_override(o) }
    json = {"Constants" => [] of String, "Types" => types, "Functions" => functions, "UnicodeAliases" => [] of String}.to_json
    file = WinMD::File.from_json(json, "System.Hypervisor.json")
    file.process_overrides
    file.render.gsub("\r\n", "\n")
  ensure
    WinMD.dll_architectures = old if old
    overrides.try &.each { |o| WinMD::FunOverride.overrides.delete(o) }
  end

  # The linker command Crystal prints for `target`, or the compiler's error.
  private def self.compile(source : String, target : String, flags = [] of String) : {Bool, String}
    path = ::File.tempname("winmd_architecture_overrides_spec")
    bridge = ECR.render("./src/winmd/ecr/libc_bridge.ecr")
    ::File.write("#{path}.cr", source.gsub(/^require [^\n]*libc_bridge[^\n]*$/m, bridge))
    output = IO::Memory.new
    # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
    status = Process.run("crystal", ["build", "--cross-compile", "--target", target, "-o", path, "#{path}.cr"] + flags, env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    {status.success?, output.to_s}
  ensure
    {".cr", ".obj"}.each { |extension| ::File.delete?("#{path}#{extension}") } if path
  end

  # Fails to compile, naming the actual size, unless `type` has `size` bytes.
  private def self.size_check(type : String, size : Int32) : String
    "x = uninitialized UInt8[sizeof(Win32cr::System::Hypervisor::#{type})]\ny : UInt8[#{size}] = x\n"
  end

  describe "architecture overrides" do
    it "links a DLL and declares its functions only where the DLL exists" do
      code = render(functions: [function("Everywhere", "common.dll"), function("Emulate", "Emulation.dll")], dlls: {"emulation" => ["X64"]})
      call = "Win32cr::System::Hypervisor.emulate\n"

      success, output = compile("#{code}\nWin32cr::System::Hypervisor.everywhere\n#{call}", X64, ["-Dwin32cr_link"])
      success.should be_true, output
      output.should contain("emulation.lib")
      output.should contain("common.lib")

      success, output = compile("#{code}\nWin32cr::System::Hypervisor.everywhere\n", ARM64, ["-Dwin32cr_link"])
      success.should be_true, output
      output.should_not contain("emulation.lib")
      output.should contain("common.lib")

      success, output = compile("#{code}\nWin32cr::System::Hypervisor.everywhere\n#{call}", X64)
      success.should be_true, output
      output.should_not contain("emulation.lib")
      output.should_not contain("common.lib")

      # Calling a function of the lib itself links the libraries without the flag.
      success, output = compile("#{code}\nWin32cr::System::Hypervisor::C.Everywhere\n", X64)
      success.should be_true, output
      output.should contain("common.lib")

      success, output = compile("#{code}\n#{call}", ARM64)
      success.should be_false
      output.should contain("undefined method 'emulate'")
    end

    it "limits a single function to an architecture" do
      rule = override("GetCpuid", "function", {"type" => "architectures", "architectures" => ["X64"]})
      code = render(functions: [function("GetCpuid", "common.dll"), function("Everywhere", "common.dll")], overrides: [rule])
      code.should contain("{% if flag?(:x86_64) %}\n  def getCpuid")
      code.scan("flag?(:x86_64)").size.should eq(2)
    end

    it "uses another type in a struct on one architecture" do
      types = [
        type("Struct", "X64_FEATURES", {"a" => native("UInt32")}, architectures: ["X64"]),
        type("Struct", "ARM64_FEATURES", {"a" => native("UInt64")}, architectures: ["Arm64"]),
        type("Struct", "BANKS", {"Anonymous" => ref("_Anonymous_e__Struct")}, architectures: ["X64", "Arm64"],
          nested: [type("Struct", "_Anonymous_e__Struct", {"Bank0" => ref("X64_FEATURES")})]),
      ]
      code = render(types, overrides: [override("BANKS", "struct", {"type" => "referenced_type", "key" => "X64_FEATURES", "value" => "ARM64_FEATURES"})])
      {X64 => 4, ARM64 => 8}.each do |target, size|
        success, output = compile("#{code}\n#{size_check("BANKS", size)}", target)
        success.should be_true, "#{target}: #{output}"
      end
    end

    it "leaves a field out of a struct on one architecture" do
      types = [type("Union", "PARAMETERS", {"Interrupt" => native("UInt64"), "Event" => native("UInt32")})]
      code = render(types, overrides: [override("PARAMETERS", "struct", {"type" => "missing_field", "key" => "Interrupt"})])
      code.should contain("{% if flag?(:i386) || flag?(:x86_64) %}")
      {X64 => 8, ARM64 => 4}.each do |target, size|
        success, output = compile("#{code}\n#{size_check("PARAMETERS", size)}", target)
        success.should be_true, "#{target}: #{output}"
      end
    end

    it "leaves a struct alone when the override no longer fits the metadata" do
      types = [type("Struct", "BANKS", {"Bank0" => native("UInt32")})]
      code = render(types, overrides: [override("BANKS", "struct", {"type" => "referenced_type", "key" => "X64_FEATURES", "value" => "ARM64_FEATURES"})])
      code.should eq(render(types))
    end
  end
end
