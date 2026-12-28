require "../spec_helper"
require "../../src/winmd"

# Interface methods and function types that take a callback.
module WinMD::CallbacksSpec
  private def self.native(name : String)
    {"Kind" => "Native", "Name" => name}
  end

  private def self.pointer(name : String)
    {"Kind" => "PointerTo", "Child" => native(name)}
  end

  private def self.params(params)
    params.map { |name, type| {"Name" => name, "Type" => type, "Attrs" => [] of String} }
  end

  private def self.signature(name : String, params)
    {
      "Name" => name, "Architectures" => [] of String, "Platform" => nil, "SetLastError" => false,
      "ReturnType" => native("Int32"), "ReturnAttrs" => [] of String, "Attrs" => [] of String, "Params" => params(params),
    }
  end

  # A file with an interface whose `Enumerate` takes a callback and then a
  # number, and function types with the callback in the middle and at the end.
  private def self.render : String
    callback = {"Kind" => "ApiRef", "Name" => "ENUM_TYPES", "TargetKind" => "FunctionPointer", "Api" => "System.Test", "Parents" => [] of String}
    types = [
      signature("ENUM_TYPES", {"handle" => pointer("Void"), "type" => pointer("UInt16"), "param" => native("Int64")}).merge({"Kind" => "FunctionPointer"}),
      signature("ENUM_RESOURCES", {"handle" => pointer("Void"), "callback" => callback, "param" => native("Int64")}).merge({"Kind" => "FunctionPointer"}),
      signature("CALLBACK_LAST", {"param" => native("Int64"), "callback" => callback}).merge({"Kind" => "FunctionPointer"}),
      {
        "Name" => "IResources", "Architectures" => [] of String, "Platform" => nil, "Kind" => "Com", "Guid" => nil, "Interface" => nil,
        "Methods" => [signature("Enumerate", {"callback" => callback, "param" => native("Int64")}), signature("Count", {"param" => native("Int64")})],
      },
    ]
    json = {"Constants" => [] of String, "Types" => types, "Functions" => [] of String, "UnicodeAliases" => [] of String}.to_json
    WinMD::File.from_json(json, "System.Test.json").render.gsub("\r\n", "\n")
  end

  describe "callbacks" do
    it "are one argument of interface methods and function types" do
      path = ::File.tempname("winmd_callbacks_spec", ".cr")
      # The vtable entry is EnumResourceTypesW(module, callback, param), so the
      # module takes the place of the object.
      ::File.write(path, <<-CRYSTAL)
        #{ECR.render("./src/winmd/ecr/libc_bridge.ecr")}
        #{render.gsub(/^require [^\n]*libc_bridge[^\n]*$/m, "")}
        # The Windows API has a namespace with this name, UI.Input.Pointer.
        module Win32cr::System::Pointer
        end
        include Win32cr::System::Test
        module Seen
          class_property param = 0_i64
        end
        kernel32 = LibC.LoadLibraryExW("kernel32.dll".to_utf16, nil, 0)
        address = LibC.GetProcAddress(kernel32, "EnumResourceTypesW").as(Void*)
        vtable = StaticArray[address, Pointer(Void).null]
        resources = IResources.new(vtable.to_unsafe.as(IResourcesVtable*))
        resources.enumerate(kernel32.as(IResources*), ENUM_TYPES.new { |_, _, param| Seen.param = param; 0 }, 777_i64)
        puts "param=\#{Seen.param}"

        callback = ENUM_TYPES.new { |_, _, param| Seen.param = param; 0 }
        ENUM_RESOURCES.new(address, Pointer(Void).null).call(kernel32.as(Void*), callback.pointer, 778_i64)
        puts "param=\#{Seen.param}"

        local = 0_i64
        begin
          resources.enumerate(kernel32.as(IResources*), ENUM_TYPES.new { |_, _, param| local = param; 0 }, 777_i64)
        rescue error : ArgumentError
          puts error.message
        end
        CRYSTAL
      output = IO::Memory.new
      # The child compiler must not inherit winmd_spec.cr's CRYSTAL_PATH.
      status = Process.run("crystal", ["run", "--no-color", path], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
      output.to_s.lines.should eq(["param=777", "param=778", "passing a closure to C is not allowed"])
    ensure
      ::File.delete?(path) if path
    end

    it "are pointers in a function type if other parameters follow" do
      code = render
      code.should contain("  # Parameter 2 is a `Win32cr::System::Test::ENUM_TYPES`, passed as its `pointer`.\n" \
                          "  alias ENUM_RESOURCES = Proc(Void*, Void*, Int64, Int32)\n")
      code.should contain("  alias CALLBACK_LAST = Proc(Int64, Win32cr::System::Test::ENUM_TYPES, Int32)\n")
    end

    it "are converted by interface methods" do
      code = render
      code.should contain(%(require "./../libc_bridge.cr"))
      code.should contain("getter enumerate : Proc(IResources*, Void*, Int64, Int32)")
      code.should contain("def enumerate(this : IResources*, callback : Win32cr::System::Test::ENUM_TYPES, param : Int64) : Int32")
    end
  end
end
