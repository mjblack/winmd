class WinMD::Method < WinMD::Base
  include WinMD::Architecture

  # Methods that Crystal's `record` defines itself. In a vtable, which is a
  # `record`, they hide the getter of an entry with the same name, so such an
  # entry is read as an instance variable. Add further names here.
  RECORD_METHODS = ["clone", "copy_with"]

  @[JSON::Field(key: "Name")]
  property name : String

  @[JSON::Field(key: "Architectures")]
  property architectures = [] of String

  @[JSON::Field(key: "Platform")]
  property platform : String | Nil

  @[JSON::Field(key: "SetLastError")]
  property set_last_error : Bool | Nil

  @[JSON::Field(key: "ReturnType")]
  property return_type : WinMD::Type

  @[JSON::Field(key: "ReturnAttrs")]
  property return_attrs = [] of String

  @[JSON::Field(key: "Params")]
  property params = [] of WinMD::Param

  @[JSON::Field(ignore: true)]
  property interface : String = ""

  # Name after `fix_param_name`, before any overload suffix is applied.
  @[JSON::Field(ignore: true)]
  property original_name : String = ""

  def after_initialize
    @name = WinMD.fix_param_name(@name)
    @original_name = @name
    super
  end

  def file=(file : WinMD::File)
    super(file)
    @return_type.file = file
    @params.each do |x|
      x.file = file
      if x.type.is_a?(WinMD::Type::ApiRef)
        inc = WinMD::Include.new(x.type.as(WinMD::Type::ApiRef).api, file)
        file.add_include(inc)
      elsif x.type.is_a?(WinMD::Type::PointerTo) && x.type.as(WinMD::Type::PointerTo).child.is_a?(WinMD::Type::ApiRef)
        inc = WinMD::Include.new(x.type.as(WinMD::Type::PointerTo).child.as(WinMD::Type::ApiRef).api, file)
        file.add_include(inc)
      end
    end
  end

  # How to read this method's entry from the vtable.
  def vtable_entry : String
    RECORD_METHODS.includes?(@name) ? "@#{@name}" : @name
  end

  def render_proc
    render_proc(@interface)
  end

  def render_proc(interface_name : String)
    ECR.render "./src/winmd/ecr/method_proc.ecr"
  end

  def render
    render(@interface)
  end

  def render(interface_name : String)
    ECR.render "./src/winmd/ecr/method.ecr"
  end

  # For a generic interface, whose vtable holds untyped pointers.
  def render_generic(interface_name : String)
    ECR.render "./src/winmd/ecr/method_generic.ecr"
  end
end