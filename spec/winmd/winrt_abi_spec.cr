require "../spec_helper"
require "file_utils"

# How the Windows Runtime's calling convention is derived from its metadata,
# first on made-up types and then by calling Windows.
module WinMD::WinrtAbiSpec
  extend self

  FOUNDATION  = Path.new(ENV["SystemRoot"]? || "C:/Windows").join("System32", "WinMetadata", "Windows.Foundation.winmd")
  RUNTIME     = 0x4000_u32
  INTERFACE   = RUNTIME | Ecma335::ApiType::TYPE_INTERFACE
  INSPECTABLE = %w(QueryInterface AddRef Release GetIids GetRuntimeClassName GetTrustLevel)

  def method(name : String, returns : String = "void", params = {} of String => String) : Ecma335::ApiMethod
    signature = Ecma335::MethodSignature.new(true, false, nil, params.size.to_u32, returns, params.values)
    list = params.map_with_index { |(n, sig), i| Ecma335::ApiParam.new(n, (i + 1).to_u16, sig) }
    Ecma335::ApiMethod.new(name, signature, list)
  end

  def type(name : String, methods : Array(Ecma335::ApiMethod), flags = INTERFACE, base : String? = nil,
           interfaces = [] of String, generics = [] of String) : Ecma335::ApiType
    Ecma335::ApiType.new("Windows.Test.#{name}", "Windows.Test", name, [] of Ecma335::ApiField, methods,
      interfaces, [] of Ecma335::ApiAttribute, generic_params: generics, flags: flags, base_type: base)
  end

  # Imports `types` and gives back the first one as it will be rendered.
  def import(*types : Ecma335::ApiType) : WinMD::Type::Com
    WinMD.init
    WinMD.module_name = "WinRT"
    root = Ecma335::MetadataRoot.new(0_u32, 1_u16, 1_u16, "", [] of Ecma335::StreamHeader)
    assembly = Ecma335::ParsedAssembly.new(0_u32, 0_u32, root, Ecma335::ApiModel.new(types.to_a))
    WinMD::Ecma335Importer.new(assembly).import.first.com_interfaces.first
  ensure
    WinMD.module_name = "win32cr"
  end

  # The vtable entry of the last method in `type`, without `this`.
  def last_entry(type : WinMD::Type::Com) : String
    type.methods.last.render_proc("I").sub("Proc(I*, ", "Proc(").sub("Proc(I*", "Proc(")
  end

  def entry(returns : String = "void", params = {} of String => String) : String
    last_entry(import(type("I", [method("M", returns, params)])))
  end

  describe "Windows Runtime interfaces" do
    it "start with the IInspectable methods" do
      methods = import(type("IThing", [method("Open"), method("Close")])).methods
      methods.map(&.original_name).should eq(%w(query_interface add_ref release get_iids get_runtime_class_name get_trust_level open close))
    end

    it "do not inherit from the interfaces their objects also implement" do
      thing = import(type("IThing", [method("Open")], interfaces: ["Windows.Test.IOther"]), type("IOther", [method("Other")]))
      thing.resolve_methods.map(&.original_name).should_not contain("other")
    end

    it "return an HRESULT, and the return value through a last parameter" do
      entry.should eq("m : Proc(Int32)")
      entry("int32").should eq("m : Proc(Int32*, Int32)")
      entry("bool", {"name" => "string"}).should eq("m : Proc(Void*, Bool*, Int32)")
      entry("class(Windows.Test.Thing)").should eq("m : Proc(Void**, Int32)")
      entry("genericinst(Windows.Test.IList`1<string>)").should eq("m : Proc(Void**, Int32)")
    end

    it "pass an array as a length and a pointer" do
      entry(params: {"items" => "szarray(uint8)"}).should eq("m : Proc(UInt32, UInt8*, Int32)")
      entry(params: {"items" => "byref(szarray(uint8))"}).should eq("m : Proc(UInt32*, UInt8**, Int32)")
      entry("szarray(string)").should eq("m : Proc(UInt32*, Void***, Int32)")
    end

    it "ignore modifiers in signatures" do
      entry(params: {"id" => "cmod_opt(713, byref(valuetype(System.Guid)))"}).should eq("m : Proc(LibC::GUID*, Int32)")
    end

    it "name the result parameter apart from the others" do
      thing = import(type("IThing", [method("M", "int32", {"result" => "string", "result_Length" => "int32"})]))
      names = thing.methods.last.params.map(&.name)
      names.should eq(["result", "result_Length", "result__"])
    end
  end

  describe "Windows Runtime delegates" do
    it "are COM objects with an Invoke method" do
      delegate = import(type("Handler", [method(".ctor"), method("Invoke", params: {"value" => "int32"})],
        flags: RUNTIME, base: "System.MulticastDelegate"))
      delegate.methods.map(&.original_name).should eq(%w(query_interface add_ref release invoke))
      last_entry(delegate).should eq("invoke : Proc(Int32, Int32)")
    end
  end

  describe "generic Windows Runtime interfaces" do
    it "take their type parameters" do
      list = import(type("IList`1", [method("GetAt", "T", {"index" => "uint32"}), method("SetAt", params: {"index" => "uint32", "value" => "var(0)"})], generics: ["T"]))
      list.type_name.should eq("IList(T)")
      code = list.render.gsub("\r\n", "\n")
      code.should contain("struct IList(T)\n")
      code.should contain("getter get_at : Void*")
      code.should contain("def get_at(this : IList(T)*, index : UInt32, result : T*) : Int32")
      code.should contain("def set_at(this : IList(T)*, index : UInt32, value : T) : Int32")
    end
  end

  describe "generated Windows Runtime bindings" do
    unless ::File.exists?(FOUNDATION)
      pending "need #{FOUNDATION} to call Windows"
      next
    end

    it "call Windows" do
      dir = Path.new(Dir.tempdir).join("winmd_winrt_spec_#{Process.pid}")
      WinMD.init
      WinMD.module_name = "WinRT"
      WinMD.files.clear
      WinMD.process_winmd_file(FOUNDATION)
      WinMD.write_files(dir)
      ::File.copy(Path.new(__DIR__).join("..", "fixtures", "winrt_calls.cr"), dir.join("winrt_calls.cr"))
      output = IO::Memory.new
      status = Process.run("crystal", ["run", "--no-color", dir.join("winrt_calls.cr").to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
      status.success?.should be_true, output.to_s
      output.to_s.lines.map(&.strip).should eq([
        "layout: true",
        "class: Windows.Foundation.Uri",
        "host: example.com",
        "port: 8080",
        "absolute: https://example.com:8080/a?b=c",
        "equals: true",
        "rect: 1.5 2.5 3.5 4.5",
        "reference: 1.5 2.5 3.5 4.5",
        "guid: true",
        "bytes: [1, 2, 3, 250]",
        "map: size 1, found true, value 42",
        "event: 1 call, sender true",
        "failure: true",
      ])
    ensure
      WinMD.files.clear
      WinMD.module_name = "win32cr"
      FileUtils.rm_rf(dir) if dir
    end
  end
end
