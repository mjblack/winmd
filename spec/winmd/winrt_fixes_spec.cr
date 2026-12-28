require "../spec_helper"
require "../../src/winmd"

private def flags_enum(base : String, values : Hash(String, Int64)) : WinMD::Type::Enum
  json = {
    "Name"          => "E",
    "Kind"          => "Enum",
    "Architectures" => [] of String,
    "Platform"      => nil,
    "Flags"         => true,
    "Scoped"        => false,
    "IntegerBase"   => base,
    "Values"        => values.map { |n, v| {"Name" => n, "Value" => v} },
  }.to_json
  parented(WinMD::Type::Enum.from_json(json))
end

# Generation links members to their enum through File; do it directly here.
private def parented(e : WinMD::Type::Enum) : WinMD::Type::Enum
  e.members.each(&.set_parent(e))
  e
end

describe "WinMD::Ecma335Importer.type_name" do
  it "strips a generic type's arity suffix" do
    WinMD::Ecma335Importer.type_name("IVector`1").should eq("IVector")
    WinMD::Ecma335Importer.type_name("TypedEventHandler`2").should eq("TypedEventHandler")
  end

  it "leaves other names alone" do
    WinMD::Ecma335Importer.type_name("IUnknown").should eq("IUnknown")
  end
end

describe "Flags enum None/All members" do
  it "renames an All that differs from the OR of the other members" do
    e = flags_enum("UInt32", {"None" => 0_i64, "A" => 1_i64, "B" => 2_i64, "All" => 4294967295_i64})
    out = e.render
    out.should contain("All_ = 4294967295_u32")
    out.should_not match(/^\s*All = /m)
    out.should_not match(/^\s*None = /m)
  end

  it "drops an All equal to the one Crystal generates" do
    e = flags_enum("UInt32", {"A" => 1_i64, "B" => 2_i64, "All" => 3_i64})
    out = e.render
    out.should_not contain("All")
    out.should contain("A = 1_u32")
  end

  it "compares All within the enum's width (signed -1 as Int32)" do
    e = flags_enum("Int32", {"A" => 1_i64, "All" => -1_i64})
    e.render.should contain("All_ = -1_i32")
  end

  it "renames a non-zero None" do
    flags_enum("UInt32", {"None" => 4_i64, "A" => 1_i64}).render.should contain("None_ = 4_u32")
  end

  it "renders a flags enum with only None = 0 as a plain enum" do
    out = flags_enum("UInt32", {"None" => 0_i64}).render
    out.should contain("None = 0_u32")
    out.should_not contain("@[Flags]")
  end

  it "leaves non-flags enums alone" do
    json = {"Name" => "E", "Kind" => "Enum", "Architectures" => [] of String, "Platform" => nil,
            "Flags" => false, "Scoped" => false, "IntegerBase" => "Int32",
            "Values" => [{"Name" => "All", "Value" => 0}]}.to_json
    parented(WinMD::Type::Enum.from_json(json)).render.should contain("All = 0_i32")
  end

  it "produces enums Crystal accepts" do
    src = [
      flags_enum("UInt32", {"None" => 0_i64, "A" => 1_i64, "All" => 4294967295_i64}),
      flags_enum("UInt32", {"None" => 0_i64}),
    ].map_with_index { |e, i| "module M#{i}\n#{e.render}\nend" }.join("\n")
    dir = Path.new(Dir.tempdir).join("winmd_enum_spec_#{Process.pid}")
    Dir.mkdir_p(dir)
    path = dir.join("e.cr")
    ::File.write(path, src + "\np M0::E::All_, M0::E::All, M1::E::None\n")
    output = IO::Memory.new
    status = Process.run("crystal", ["build", "--no-codegen", path.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    status.success?.should be_true, output.to_s + "\n" + src
  end
end
