# Run by winrt_abi_spec.cr next to bindings generated from
# Windows.Foundation.winmd: calls Windows through them and prints what it gets.
require "./src/win_rt/windows/foundation"
require "./src/win_rt/windows/foundation/collections"

include WinRT::Windows::Foundation

@[Link("runtimeobject")]
lib LibWinRT
  fun RoInitialize(type : Int32) : Int32
  fun RoActivateInstance(name : Void*, instance : Void**) : Int32
  fun RoGetActivationFactory(name : Void*, iid : LibC::GUID*, factory : Void**) : Int32
  fun WindowsCreateString(source : UInt16*, length : UInt32, string : Void**) : Int32
  fun WindowsGetStringRawBuffer(string : Void*, length : UInt32*) : UInt16*
end

def check(hresult : Int32) : Nil
  raise "HRESULT 0x#{hresult.to_u32!.to_s(16)}" if hresult < 0
end

def hstring(text : String) : Void*
  chars = text.to_utf16
  check LibWinRT.WindowsCreateString(chars, chars.size, out string)
  string
end

def text(string : Void*) : String
  chars = LibWinRT.WindowsGetStringRawBuffer(string, out length)
  String.from_utf16(Slice.new(chars, length))
end

def factory(name : String, type : T.class) : T* forall T
  iid = T::GUID
  check LibWinRT.RoGetActivationFactory(hstring(name), pointerof(iid), out result)
  result.as(T*)
end

def query(object : Void*, type : T.class, iid : LibC::GUID = T::GUID) : T* forall T
  result = Pointer(Void).null
  check object.as(IClosable*).value.query_interface(object.as(IClosable*), pointerof(iid), pointerof(result))
  result.as(T*)
end

check LibWinRT.RoInitialize(1)

# Every vtable is as large as its C counterpart, generic or not.
puts "layout: #{sizeof(IClosableVtable) == 7 * 8 && sizeof(Collections::IMapVtable) == 13 * 8 && sizeof(IReference(Rect)) == 8}"

# Strings, objects, numbers and booleans
uris = factory("Windows.Foundation.Uri", IUriRuntimeClassFactory)
object = Pointer(Void).null
check uris.value.create_uri(uris, hstring("https://example.com:8080/a?b=c"), pointerof(object))
uri = query(object, IUriRuntimeClass)
string = Pointer(Void).null
check uri.value.get_runtime_class_name(uri, pointerof(string))
puts "class: #{text(string)}"
check uri.value.get_Host(uri, pointerof(string))
puts "host: #{text(string)}"
port = 0
check uri.value.get_Port(uri, pointerof(port))
puts "port: #{port}"
check uri.value.get_AbsoluteUri(uri, pointerof(string))
puts "absolute: #{text(string)}"
equals = false
check uri.value.equals(uri, object, pointerof(equals))
puts "equals: #{equals}"

# Structs by value and through pointers, also as a type parameter
values = factory("Windows.Foundation.PropertyValue", IPropertyValueStatics)
check values.value.create_rect(values, Rect.new(1.5_f32, 2.5_f32, 3.5_f32, 4.5_f32), pointerof(object))
rect = Rect.new(0_f32, 0_f32, 0_f32, 0_f32)
value = query(object, IPropertyValue)
check value.value.get_rect(value, pointerof(rect))
puts "rect: #{rect.x} #{rect.y} #{rect.width} #{rect.height}"
rect = Rect.new(0_f32, 0_f32, 0_f32, 0_f32)
rect_id = LibC::GUID.new(0x80423f11_u32, 0x054f_u16, 0x5eac_u16, StaticArray[0xaf_u8, 0xd3_u8, 0x63_u8, 0xb6_u8, 0xce_u8, 0x15_u8, 0xe7_u8, 0x7b_u8])
reference = query(object, IReference(Rect), rect_id)
check reference.value.get_Value(reference, pointerof(rect))
puts "reference: #{rect.x} #{rect.y} #{rect.width} #{rect.height}"
check values.value.create_guid(values, IClosable::GUID, pointerof(object))
value = query(object, IPropertyValue)
guid = IUriRuntimeClass::GUID
check value.value.get_guid(value, pointerof(guid))
puts "guid: #{guid == IClosable::GUID}"

# Arrays, passed to Windows and received from it
bytes = Bytes[1, 2, 3, 250]
check values.value.create_u_int8_array(values, bytes.size.to_u32, bytes.to_unsafe, pointerof(object))
value = query(object, IPropertyValue)
length = 0_u32
data = Pointer(UInt8).null
check value.value.get_u_int8_array(value, pointerof(length), pointerof(data))
puts "bytes: #{Slice.new(data, length).to_a}"

# A generic collection
alias Map = Collections::IMap(Void*, Void*)
map_id = LibC::GUID.new(0x1b0d3570_u32, 0x0877_u16, 0x5ec2_u16, StaticArray[0x8a_u8, 0x2c_u8, 0x3b_u8, 0x95_u8, 0x39_u8, 0x50_u8, 0x6a_u8, 0xca_u8])
check LibWinRT.RoActivateInstance(hstring("Windows.Foundation.Collections.PropertySet"), pointerof(object))
map = query(object, Map, map_id)
check values.value.create_int32(values, 42, pointerof(object))
replaced = true
check map.value.insert(map, hstring("answer"), object, pointerof(replaced))
size = 0_u32
check map.value.get_Size(map, pointerof(size))
found = false
check map.value.has_key(map, hstring("answer"), pointerof(found))
check map.value.lookup(map, hstring("answer"), pointerof(object))
value = query(object, IPropertyValue)
number = 0
check value.value.get_int32(value, pointerof(number))
puts "map: size #{size}, found #{found}, value #{number}"

# An event, handled by a delegate implemented here
alias Handler = TypedEventHandler(Void*, Void*)

class Closed
  class_property calls = 0
  class_property sender = Pointer(Void).null

  # What the handler is: IUnknown, IAgileObject and
  # TypedEventHandler<IMemoryBufferReference, Object>.
  IDS = {
    LibC::GUID.new(0_u32, 0_u16, 0_u16, StaticArray[0xc0_u8, 0_u8, 0_u8, 0_u8, 0_u8, 0_u8, 0_u8, 0x46_u8]),
    LibC::GUID.new(0x94ea2b94_u32, 0xe9cc_u16, 0x49e0_u16, StaticArray[0xc0_u8, 0xff_u8, 0xee_u8, 0x64_u8, 0xca_u8, 0x8f_u8, 0x5b_u8, 0x90_u8]),
    LibC::GUID.new(0xf4637d4a_u32, 0x0760_u16, 0x5431_u16, StaticArray[0xbf_u8, 0xc0_u8, 0x24_u8, 0xeb_u8, 0x1d_u8, 0x4f_u8, 0x6c_u8, 0x4f_u8]),
  }

  def self.query(this : Handler*, iid : LibC::GUID*, result : Void**) : Int32
    known = IDS.includes?(iid.value)
    result.value = known ? this.as(Void*) : Pointer(Void).null
    known ? 0 : 0x80004002_u32.to_i32!
  end
end

handler_vtable = TypedEventHandlerVtable.new(
  ->(this : Handler*, iid : LibC::GUID*, result : Void**) { Closed.query(this, iid, result) }.pointer,
  ->(this : Handler*) { 1_u32 }.pointer,
  ->(this : Handler*) { 1_u32 }.pointer,
  ->(this : Handler*, sender : Void*, args : Void*) { Closed.calls += 1; Closed.sender = sender; 0 }.pointer)
handler = Handler.new(pointerof(handler_vtable))
buffers = factory("Windows.Foundation.MemoryBuffer", IMemoryBufferFactory)
check buffers.value.create(buffers, 16_u32, pointerof(object))
buffer = query(object, IMemoryBuffer)
check buffer.value.create_reference(buffer, pointerof(object))
opened = query(object, IMemoryBufferReference)
token = EventRegistrationToken.new(0_i64)
check opened.value.add_Closed(opened, pointerof(handler).as(Void*), pointerof(token))
closable = query(object, IClosable)
check closable.value.close(closable)
puts "event: #{Closed.calls} call, sender #{Closed.sender == object}"

# A failure comes back as an HRESULT
puts "failure: #{uris.value.create_uri(uris, hstring("not a uri"), pointerof(object)) < 0}"
