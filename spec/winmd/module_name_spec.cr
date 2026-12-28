require "../spec_helper"
require "../../src/winmd"
require "ecr"

private def module_name(name : String) : Tuple(String, String)
  WinMD.module_name = name
  {WinMD.top_level_namespace, WinMD.output_dir.to_s}
ensure
  WinMD.module_name = "win32cr"
end

describe "WinMD.module_name=" do
  it "keeps the default as Win32cr / win32cr" do
    module_name("win32cr").should eq({"Win32cr", "win32cr"})
  end

  it "keeps CamelCase names as given" do
    module_name("WinUI").should eq({"WinUI", "win_ui"})
    module_name("WinRT").should eq({"WinRT", "win_rt"})
  end

  it "converts snake_case names to CamelCase" do
    module_name("win_ui_xaml").should eq({"WinUiXaml", "win_ui_xaml"})
  end

  it "rejects names that are not Crystal constants" do
    expect_raises(ArgumentError) { WinMD.module_name = "Win-UI" }
    expect_raises(ArgumentError) { WinMD.module_name = "1win" }
    expect_raises(ArgumentError) { WinMD.module_name = "" }
  end

  it "uses the module name in the generated ComPtr" do
    WinMD.module_name = "WinUI"
    com_ptr = ECR.render("./src/winmd/ecr/com_ptr.ecr")
    com_ptr.should_not contain("Win32cr")
    com_ptr.should contain("WinUI::System::Com::C.CoCreateInstance")
  ensure
    WinMD.module_name = "win32cr"
  end
end

describe "library_main.ecr" do
  it "requires com_ptr and macros by default" do
    main = ECR.render("./src/winmd/ecr/library_main.ecr")
    main.should contain(%(require "./macros"))
    main.should contain(%(require "./win32cr/com_ptr"))
  end

  it "omits the requires when com_ptr and macros are skipped" do
    WinMD.write_com_ptr = false
    WinMD.write_macros = false
    main = ECR.render("./src/winmd/ecr/library_main.ecr")
    main.should_not contain("macros")
    main.should_not contain("com_ptr")
    main.should contain(%(require "./win32cr/libc_bridge"))
  ensure
    WinMD.write_com_ptr = true
    WinMD.write_macros = true
  end
end
