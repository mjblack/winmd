require "../spec_helper"
require "file_utils"

# Builds the metadata of small made-up .winmd files, so that these specs need
# no fixture.
module WinMD::MultipleWinmdSpec
  extend self

  NESTED  = 0x02000002_u32 # The same token in every file, as in real ones.
  RUNTIME =     0x4000_u32
  STATIC  =     0x0180_u32 # abstract + sealed

  def assembly(*types : Ecma335::ApiType) : Ecma335::ParsedAssembly
    root = Ecma335::MetadataRoot.new(0_u32, 1_u16, 1_u16, "", [] of Ecma335::StreamHeader)
    Ecma335::ParsedAssembly.new(0_u32, 0_u32, root, Ecma335::ApiModel.new(types.to_a))
  end

  def type(full_name : String, base : String? = nil, fields = {} of String => String, methods = [] of Ecma335::ApiMethod,
           flags = 0_u32, token : UInt32? = nil, nested = [] of UInt32) : Ecma335::ApiType
    namespace, _, name = full_name.rpartition('.')
    Ecma335::ApiType.new(full_name, namespace, name, fields.map { |n, sig| Ecma335::ApiField.new(n, sig) }, methods,
      [] of String, [] of Ecma335::ApiAttribute, base_type: base, flags: flags, token: token, nested_type_tokens: nested)
  end

  def struct_type(full_name : String, fields, **options) : Ecma335::ApiType
    type(full_name, "System.ValueType", fields, **options)
  end

  def enum_type(full_name : String, values : Hash(String, Int32), **options) : Ecma335::ApiType
    namespace, _, name = full_name.rpartition('.')
    fields = [Ecma335::ApiField.new("value__", "int32")]
    values.each { |n, v| fields << Ecma335::ApiField.new(n, constant_value: v.to_s, constant_type: "int32") }
    Ecma335::ApiType.new(full_name, namespace, name, fields, [] of Ecma335::ApiMethod, [] of String,
      [] of Ecma335::ApiAttribute, base_type: "System.Enum", flags: RUNTIME)
  end

  # The class holding a namespace's functions in Win32 metadata.
  def functions(namespace : String, imports : Hash(String, String)) : Ecma335::ApiType
    signature = Ecma335::MethodSignature.new(false, false, nil, 0_u32, "void", [] of String)
    methods = imports.map { |name, dll| Ecma335::ApiMethod.new(name, signature, native_import: name, native_module: dll) }
    type("#{namespace}.Apis", "System.Object", methods: methods, flags: STATIC)
  end

  def import(*assemblies : Ecma335::ParsedAssembly) : WinMD::Ecma335Importer
    WinMD::Ecma335Importer.new(assemblies.to_a)
  end

  # The intermediate document of `namespace`.
  def document(importer : WinMD::Ecma335Importer, namespace : String) : JSON::Any
    JSON.parse(importer.namespace_json(namespace))
  end

  def names(document : JSON::Any, kind : String = "Types") : Array(String)
    document[kind].as_a.map(&.["Name"].as_s)
  end

  # The type of the first field of the first type in `namespace`.
  def field_type(importer : WinMD::Ecma335Importer, namespace : String) : JSON::Any
    document(importer, namespace)["Types"][0]["Fields"][0]["Type"]
  end

  def with_dir(&)
    dir = Path.new(Dir.tempdir).join("winmd_multiple_spec_#{Process.pid}")
    Dir.mkdir_p(dir)
    yield dir
  ensure
    FileUtils.rm_rf(dir) if dir
  end

  describe "importing several .winmd files" do
    it "merges a namespace the files share into one document" do
      importer = import(
        assembly(struct_type("Windows.Foundation.Point", {"X" => "float32"}, flags: RUNTIME)),
        assembly(struct_type("Windows.Foundation.Size", {"Width" => "float32"}, flags: RUNTIME)))
      importer.namespaces.should eq(["Windows.Foundation"])
      names(document(importer, "Windows.Foundation")).should eq(["Point", "Size"])
      importer.duplicate_types.should be_empty
    end

    it "resolves structs and enums defined in another file, in either order" do
      point = assembly(struct_type("Windows.Foundation.Point", {"X" => "float32"}, flags: RUNTIME))
      user = assembly(struct_type("Windows.UI.Pointer", {"Position" => "valuetype(Windows.Foundation.Point)"}, flags: RUNTIME))
      [import(point, user), import(user, point)].each do |importer|
        ref = field_type(importer, "Windows.UI")
        ref["Kind"].should eq("ApiRef")
        ref["Name"].should eq("Point")
        ref["Api"].should eq("Windows.Foundation")
        importer.missing_value_types.should be_empty
      end
    end

    it "keeps Windows Runtime classes, interfaces and delegates as pointers" do
      delegate = type("Windows.Foundation.Handler", "System.MulticastDelegate", flags: RUNTIME)
      klass = type("Windows.Foundation.Uri", "System.Object", flags: RUNTIME)
      interface = type("Windows.Foundation.IClosable", flags: RUNTIME | Ecma335::ApiType::TYPE_INTERFACE)
      {delegate, klass, interface}.each do |target|
        user = struct_type("Windows.UI.Holder", {"Value" => "class(#{target.full_name})"}, flags: RUNTIME)
        importer = import(assembly(user), assembly(target))
        field_type(importer, "Windows.UI")["Kind"].should eq("PointerTo")
        importer.missing_value_types.should be_empty
      end
    end

    it "resolves function pointers of metadata that is not Windows Runtime" do
      callback = type("Windows.Wdk.System.CALLBACK", "System.MulticastDelegate")
      user = struct_type("Windows.Wdk.Storage.OPTIONS", {"Done" => "class(Windows.Wdk.System.CALLBACK)"})
      ref = field_type(import(assembly(user), assembly(callback)), "Windows.Wdk.Storage")
      ref["Kind"].should eq("ApiRef")
      ref["TargetKind"].should eq("FunctionPointer")
    end

    it "reports structs and enums that no file defines" do
      importer = import(assembly(struct_type("Windows.UI.Pointer", {
        "Position" => "valuetype(Windows.Foundation.Point)",
        "Id"       => "valuetype(System.Guid)",
        "Source"   => "class(Windows.Foundation.Uri)",
      }, flags: RUNTIME)))
      field_type(importer, "Windows.UI")["Kind"].should eq("PointerTo")
      importer.missing_value_types.to_a.should eq(["Windows.Foundation.Point"])
    end

    it "uses the first definition of a type and reports the others" do
      first = assembly(struct_type("Windows.Foundation.Point", {"X" => "float32"}, flags: RUNTIME))
      second = assembly(struct_type("Windows.Foundation.Point", {"Other" => "float64"}, flags: RUNTIME))
      importer = import(first, second)
      types = document(importer, "Windows.Foundation")["Types"].as_a
      types.size.should eq(1)
      types[0]["Fields"][0]["Name"].should eq("X")
      importer.duplicate_types.to_a.should eq(["Windows.Foundation.Point"])
    end

    it "keeps a name that one file repeats, as it does per architecture" do
      importer = import(assembly(
        struct_type("Windows.Win32.System.CONTEXT", {"Rax" => "uint64"}),
        struct_type("Windows.Win32.System.CONTEXT", {"X0" => "uint64"})))
      names(document(importer, "Windows.Win32.System")).should eq(["CONTEXT", "CONTEXT"])
      importer.duplicate_types.should be_empty
    end

    it "merges functions of a namespace and skips the ones an earlier file has" do
      importer = import(
        assembly(functions("Windows.Win32.System", {"Open" => "a.dll", "Close" => "a.dll"})),
        assembly(functions("Windows.Win32.System", {"Close" => "b.dll", "Read" => "b.dll"})))
      doc = document(importer, "Windows.Win32.System")
      names(doc, "Functions").should eq(["Open", "Close", "Read"])
      doc["Functions"].as_a.map(&.["DllImport"].as_s).should eq(["a", "a", "b"])
    end

    it "looks nested types up in the file of their enclosing type" do
      assemblies = {"A", "B"}.map do |id|
        assembly(
          struct_type("Windows.Win32.#{id}.OUTER", {"Inner" => "valuetype(_Inner)"}, nested: [NESTED]),
          struct_type("_Inner", {"from#{id}" => "int32"}, token: NESTED))
      end
      importer = import(*assemblies)
      {"A", "B"}.each do |id|
        nested = document(importer, "Windows.Win32.#{id}")["Types"][0]["NestedTypes"][0]
        nested["Fields"][0]["Name"].should eq("from#{id}")
      end
    end

    it "generates one library that compiles, with the right struct sizes" do
      foundation = assembly(
        struct_type("Windows.Foundation.Rect", {"X" => "float32", "Y" => "float32", "Width" => "float32", "Height" => "float32"}, flags: RUNTIME),
        enum_type("Windows.Foundation.Unit", {"Pixel" => 0, "Inch" => 1}))
      ui = assembly(struct_type("Windows.UI.Box", {
        "Bounds" => "valuetype(Windows.Foundation.Rect)", "Unit" => "valuetype(Windows.Foundation.Unit)",
      }, flags: RUNTIME))
      WinMD.init
      WinMD.module_name = "WinRT"
      WinMD.files.clear
      import(ui, foundation).import.each { |file| WinMD.add_file(file) }
      with_dir do |dir|
        WinMD.write_files(dir)
        driver = dir.join("driver.cr")
        ::File.write(driver, %(require "./src/win_rt/windows/ui"\nprint sizeof(WinRT::Windows::UI::Box)\n))
        output = IO::Memory.new
        status = Process.run("crystal", ["run", "--no-color", driver.to_s], env: {"CRYSTAL_PATH" => nil}, output: output, error: output)
        status.success?.should be_true, output.to_s
        output.to_s.should eq("20")
      end
    ensure
      WinMD.files.clear
      WinMD.module_name = "win32cr"
    end
  end

  describe WinMD::InputFiles do
    it "takes the last path as the destination" do
      WinMD::InputFiles.split(["a.winmd", "b.winmd", "out"]).should eq({[Path["a.winmd"], Path["b.winmd"]], Path["out"]})
      WinMD::InputFiles.split(["json", "out"]).should eq({[Path["json"]], Path["out"]})
    end

    it "uses the default destination when none is given" do
      WinMD::InputFiles.split(["json"]).should eq({[Path["json"]], Path["win32cr"]})
      WinMD::InputFiles.split(["a.winmd", "B.WINMD"]).should eq({[Path["a.winmd"], Path["B.WINMD"]], Path["win32cr"]})
    end

    it "expands directories and drops repeated files" do
      with_dir do |dir|
        {"b.winmd", "a.WinMD", "notes.txt"}.each { |name| ::File.write(dir.join(name), "") }
        files = WinMD::InputFiles.expand([dir.join("b.winmd"), dir])
        files.map(&.basename).should eq(["b.winmd", "a.WinMD"])
      end
    end

    it "rejects missing files and directories without metadata" do
      with_dir do |dir|
        expect_raises(ArgumentError, "no such file") { WinMD::InputFiles.expand([dir.join("missing.winmd")]) }
        expect_raises(ArgumentError, "no .winmd files") { WinMD::InputFiles.expand([dir]) }
      end
    end
  end
end
