require "../spec_helper"
require "../../src/winmd"

# Some types exist once per architecture under the same name, with different
# contents. Every copy has to be guarded, or Crystal sees a redefinition.
module WinMD::ArchitectureSpec
  private def self.enum_json(architectures : Array(String), members : Hash(String, Int32)) : String
    {
      "Name"          => "WHV_REGISTER_NAME",
      "Architectures" => architectures,
      "Platform"      => nil,
      "Kind"          => "Enum",
      "Flags"         => false,
      "Scoped"        => false,
      "Values"        => members.map { |name, value| {"Name" => name, "Value" => value} },
      "IntegerBase"   => "Int32",
    }.to_json
  end

  private def self.render(architectures : Array(String), members : Hash(String, Int32)) : String
    json = %({"Constants": [], "Types": [#{enum_json(architectures, members)}], "Functions": [], "UnicodeAliases": []})
    file = WinMD::File.from_json(json, "System.Hypervisor.json")
    file.types.first.as(WinMD::Type::Enum).render.to_s.gsub("\r\n", "\n")
  end

  private def self.compile(source : String, target : String) : {Bool, String}
    path = ::File.tempname("winmd_architecture_spec", ".cr")
    ::File.write(path, source)
    output = IO::Memory.new
    # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
    status = Process.run("crystal", ["build", "--no-codegen", "--target", target, path], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    {status.success?, output.to_s}
  ensure
    ::File.delete?(path) if path
  end

  describe "WinMD::Architecture" do
    arm64 = {"WHvArm64RegisterX0" => 131072}
    x64 = {"WHvX64RegisterRax" => 0}

    it "guards architecture-specific enums" do
      render(["X64"], x64).should start_with("  {% if flag?(:x86_64) %}\n  enum WHV_REGISTER_NAME\n")
      render(["X64"], x64).should end_with("  end\n  {% end %}")
      render(["X86", "X64"], x64).should contain("{% if flag?(:i386) || flag?(:x86_64) %}")
    end

    it "guards architecture-specific enums without members" do
      render(["X64"], {} of String => Int32).should contain("{% if flag?(:x86_64) %}\nalias WHV_REGISTER_NAME = LibC::Int\n")
    end

    it "uses the flag Crystal sets for ARM64 targets" do
      render(["Arm64"], arm64).should contain("{% if flag?(:aarch64) %}")
    end

    it "guards architecture-specific interfaces" do
      interface = {"Name" => "IThing", "Architectures" => ["X64"], "Platform" => nil, "Kind" => "Com", "Guid" => nil,
                   "Attrs" => [] of String, "Interface" => nil, "Methods" => [] of String}.to_json
      json = %({"Constants": [], "Types": [#{interface}], "Functions": [], "UnicodeAliases": []})
      source = WinMD::File.from_json(json, "System.Hypervisor.json").com_interfaces.first.render
      {"x86_64-windows-msvc" => true, "aarch64-windows-msvc" => false}.each do |target, defined|
        success, output = compile("module Hypervisor\n#{source}\nend\nHypervisor::IThing\n", target)
        success.should eq(defined), "#{target}: #{output}"
        output.should contain("undefined constant Hypervisor::IThing") unless defined
      end
    end

    it "leaves enums for all architectures unguarded" do
      render([] of String, x64).should_not contain("{%")
    end

    it "renders per-architecture copies of an enum that compile for each target" do
      enums = "module Hypervisor\n#{render(["Arm64"], arm64)}\n#{render(["X64"], x64)}\nend\n"
      {
        "x86_64-windows-msvc"  => "Hypervisor::WHV_REGISTER_NAME::WHvX64RegisterRax",
        "aarch64-windows-msvc" => "Hypervisor::WHV_REGISTER_NAME::WHvArm64RegisterX0",
      }.each do |target, member|
        success, output = compile("#{enums}#{member}\n", target)
        success.should be_true, "#{target}: #{output}"
      end
    end
  end
end
