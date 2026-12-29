require "../spec_helper"
require "../../src/winmd"

# Windows packs some structs. The generated types have to put every field where
# Windows expects it, or calls that take them fail or read the wrong values.
module WinMD::StructLayoutSpec
  private def self.native(name : String)
    {"Kind" => "Native", "Name" => name}
  end

  private def self.pointer
    {"Kind" => "PointerTo", "Child" => native("Byte")}
  end

  private def self.array(child, size : Int32)
    {"Kind" => "Array", "Shape" => {"Size" => size}, "Child" => child}
  end

  private def self.reference(name : String, target_kind = "Default")
    {"Kind" => "ApiRef", "Name" => name, "TargetKind" => target_kind, "Api" => "Test", "Parents" => [] of String}
  end

  private def self.struct_json(name : String, packing : Int32, fields, kind = "Struct", architectures = [] of String) : String
    {
      "Name"          => name,
      "Architectures" => architectures,
      "Platform"      => nil,
      "Kind"          => kind,
      "Size"          => 0,
      "PackingSize"   => packing,
      "Fields"        => fields.map { |field, type| {"Name" => field, "Type" => type, "Attrs" => [] of String} }.to_a,
      "NestedTypes"   => [] of String,
      "Comment"       => nil,
    }.to_json
  end

  private def self.file(*types : String) : WinMD::File
    WinMD::File.from_json(%({"Constants": [], "Types": [#{types.join(", ")}], "Functions": [], "UnicodeAliases": []}), "Test.json")
  end

  private def self.render(file : WinMD::File, name : String) : String
    file.types_named(name).first.render.to_s.gsub("\r\n", "\n")
  end

  # Checks what the compiler makes of the generated types, in one program.
  private def self.layouts(file : WinMD::File) : Hash(String, Array(Int32))
    names = file.types.map(&.as(WinMD::Type::Struct).name)
    source = String.build do |io|
      io << "module Win32cr\nend\n\nmodule Win32cr::Test\n"
      names.each { |name| io << render(file, name) << '\n' }
      io << <<-CRYSTAL
        end

        def report(type : T.class) forall T
          print {{ T.name.split("::").last }}, ' ', sizeof(T)
          {% for field in T.instance_vars %}
            {% unless field.name.starts_with?("__packing_gap") %}
              print ' ', offsetof(T, @{{ field.name }})
            {% end %}
          {% end %}
          puts
        end

        CRYSTAL
      names.each { |name| io << "report(Win32cr::Test::" << name << ")\n" }
    end
    path = ::File.tempname("winmd_struct_layout_spec", ".cr")
    ::File.write(path, source)
    output = IO::Memory.new
    # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
    status = Process.run("crystal", ["run", "--no-debug", path], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
    raise output.to_s unless status.success?
    output.to_s.lines.to_h do |line|
      name, *numbers = line.split
      {name, numbers.map(&.to_i)}
    end
  ensure
    ::File.delete?(path) if path
  end

  describe "WinMD::StructLayout" do
    WinMD.init # loads the Crystal names of the native types

    types = file(
      struct_json("Natural", 0, {"a" => native("UInt16"), "b" => pointer}),
      struct_json("Packing8", 8, {"a" => native("UInt16"), "b" => pointer}),
      struct_json("Packing1", 1, {"a" => native("Int32"), "b" => pointer}),
      struct_json("Packing2", 2, {"a" => native("Byte"), "b" => native("UInt32")}),
      struct_json("Packing4", 4, {"a" => pointer, "b" => native("UInt16")}),
      struct_json("Outer", 0, {"a" => native("UInt16"), "b" => reference("Packing4"), "c" => native("Guid")}),
      struct_json("AlignmentOnly", 1, {"a" => native("UInt32")}),
      struct_json("InArray", 0, {"a" => native("Byte"), "b" => array(reference("AlignmentOnly"), 3)}),
      struct_json("Union", 0, {"a" => reference("Packing2"), "b" => array(native("Byte"), 7)}, kind: "Union"),
      struct_json("SLIST_ENTRY", 0, {"next" => pointer}),
      struct_json("WithAligned", 4, {"a" => native("UInt32"), "b" => reference("SLIST_ENTRY"), "c" => native("UInt32")}),
      struct_json("WithUnion", 0, {"a" => native("Byte"), "b" => reference("Union")}),
    )

    it "leaves structs alone that are laid out as in Windows" do
      expected = "\n  struct %s\n    property a : UInt16\n    property b : UInt8*\n    def initialize(@a : UInt16, @b : UInt8*)\n    end\n  end\n"
      render(types, "Natural").should eq("  @[Extern]" + expected % "Natural")
      render(types, "Packing8").should eq("  @[Extern]" + expected % "Packing8")
    end

    it "packs structs whose fields leave no gap" do
      render(types, "Packing1").should start_with("  @[Extern]\n  @[Packed]\n  struct Packing1\n    property a : Int32\n    property b : UInt8*\n")
    end

    it "adds padding where Windows has a gap, without a new argument" do
      render(types, "Packing2").should eq(<<-CRYSTAL + "\n")
          @[Extern]
          @[Packed]
          struct Packing2
            property a : UInt8
            @__packing_gap1 : UInt8[1] = StaticArray(UInt8, 1).new(0_u8)
            property b : UInt32
            def initialize(@a : UInt8, @b : UInt32)
            end
          end
        CRYSTAL
    end

    it "packs only if padding is not enough" do
      render(types, "SLIST_ENTRY").should_not contain("@[Packed]")
      render(types, "SLIST_ENTRY").should contain("    @__packing_gap1 : UInt8[8] = ")
    end

    it "generates types that Crystal lays out as Windows does" do
      # The size, then the offset of each field.
      layouts(types).should eq({
        "Natural"       => [16, 0, 8],
        "Packing8"      => [16, 0, 8],
        "Packing1"      => [12, 0, 4],
        "Packing2"      => [6, 0, 2],
        "Packing4"      => [12, 0, 8],
        "Outer"         => [32, 0, 4, 16],
        "AlignmentOnly" => [4, 0],
        "InArray"       => [13, 0, 1],
        "Union"         => [8, 0, 0],
        "SLIST_ENTRY"   => [16, 0],
        "WithAligned"   => [48, 0, 16, 32],
        "WithUnion"     => [10, 0, 2],
      })
    end

    it "tells when a union is too large, because Crystal cannot pack it" do
      union = file(struct_json("TooLarge", 1, {"a" => native("UInt32"), "b" => array(native("Byte"), 5)}, kind: "Union"))
      layout = union.types.first.as(WinMD::Type::Struct).layout_on("X64").not_nil!
      layout.windows.size.should eq(5)
      layout.crystal.size.should eq(8)
      layout.exact?.should be_false
    end

    it "leaves structs alone that only exist on architectures without support" do
      x86 = file(struct_json("Old", 1, {"a" => native("Byte"), "b" => native("UInt32")}, architectures: ["X86"]))
      render(x86, "Old").should_not contain("@[Packed]")
    end

    it "declares callbacks in an array as pointers, because Crystal stores them in twice the space" do
      callback = {"Name" => "CALLBACK", "Architectures" => [] of String, "Platform" => nil, "Kind" => "FunctionPointer",
                  "SetLastError" => false, "ReturnType" => native("Void"), "ReturnAttrs" => [] of String,
                  "Attrs" => [] of String, "Params" => [] of String}.to_json
      callbacks = file(callback, struct_json("Callbacks", 0, {"list" => array(reference("CALLBACK", "FunctionPointer"), 2)}))
      render(callbacks, "Callbacks").should contain("    # The elements are a `Win32cr::Test::CALLBACK`, passed as its `pointer`.\n    property list : Void*[2]\n")
    end
  end
end
