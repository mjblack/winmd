# Runtime smoke test for freshly generated bindings.
#
# CI generates bindings into ./out (see .github/workflows/ci.yml) and then
# runs this program with `crystal run ci/smoke_generated.cr`. Unlike the
# --no-codegen checks, this links and executes the generated code, so it
# exercises loading the functions, calling conventions, struct layout, enum
# values, GUID constants and COM vtable calls against the real Win32 API.
#
# Locally:
#   bin\winmd.exe generate --source-format winmd winmd\Windows.Win32.winmd out
#   crystal run ci\smoke_generated.cr
require "c/fileapi"
require "../out/src/macros"
require "../out/src/win32cr/foundation"
require "../out/src/win32cr/system/memory"
require "../out/src/win32cr/system/threading"
require "../out/src/win32cr/system/system_information"
require "../out/src/win32cr/system/pipes"
require "../out/src/win32cr/system/com"
require "../out/src/win32cr/system/registry"
require "../out/src/win32cr/ui/shell"

alias Fd = Win32cr::Foundation
alias SysCom = Win32cr::System::Com
alias SysReg = Win32cr::System::Registry

failures = 0
check = ->(name : String, ok : Bool) do
  puts "#{ok ? "ok  " : "FAIL"} #{name}"
  failures += 1 unless ok
end

# Null-terminated UTF-16 buffer for PWSTR parameters.
def wide(text : String) : Pointer(UInt16)
  text.to_utf16.to_unsafe
end

# Plain function taking a handle and returning an integer. GetCurrentProcess
# and GetCurrentProcessId are declared by Crystal's LibC, so their wrappers
# forward to LibC instead of to the generated lib.
pid = Win32cr::System::Threading.getProcessId(Win32cr::System::Threading.getCurrentProcess)
check.call("GetProcessId returns the current pid", pid == Win32cr::System::Threading.getCurrentProcessId)

# Wrappers forwarding to LibC with argument conversions: a Flags enum where
# LibC takes a DWORD, and a BOOL result.
heap = Win32cr::System::Memory.getProcessHeap
check.call("GetProcessHeap via LibC", !heap.null?)
block = Win32cr::System::Memory.heapAlloc(heap, Win32cr::System::Memory::HEAP_FLAGS::HEAP_ZERO_MEMORY, 64_u64)
check.call("HeapAlloc via LibC", !block.null? && block.as(UInt8*)[63] == 0_u8)
check.call("HeapFree via LibC", Win32cr::System::Memory.heapFree(heap, Win32cr::System::Memory::HEAP_FLAGS.new(0_u32), block) != 0)

# LibC declares LocalFree without its return value; NULL means success.
check.call("LocalFree via LibC returns NULL", Fd.localFree(Pointer(Void).null).null?)

# LibC declares UnmapViewOfFile as returning Bool instead of BOOL.
mapping = Win32cr::System::Memory.createFileMappingA(Fd::INVALID_HANDLE_VALUE,
  Pointer(Win32cr::Security::SECURITY_ATTRIBUTES).null,
  Win32cr::System::Memory::PAGE_PROTECTION_FLAGS::PAGE_READWRITE, 0_u32, 4096_u32, Pointer(UInt8).null)
view = Win32cr::System::Memory.mapViewOfFile(mapping, Win32cr::System::Memory::FILE_MAP::FILE_MAP_WRITE, 0_u32, 0_u32, 4096_u64)
check.call("UnmapViewOfFile via LibC", !view.null? && Win32cr::System::Memory.unmapViewOfFile(view) != 0)
check.call("UnmapViewOfFile via LibC reports failure", Win32cr::System::Memory.unmapViewOfFile(Pointer(Void).null) == 0)
Fd.closeHandle(mapping)

# LibC declares the timer callback as a pointer to a Proc. The callback runs
# as an APC while this thread sleeps in an alertable wait.
class TimerCallback
  class_property argument = 0_u64
end

timer = Win32cr::System::Threading.createWaitableTimerExW(Pointer(Win32cr::Security::SECURITY_ATTRIBUTES).null,
  Pointer(UInt16).null, 0_u32, 0x1F0003_u32)
due = -10_000_i64
callback = Win32cr::System::Threading::PTIMERAPCROUTINE.new { |argument, _low, _high| TimerCallback.argument = argument.address }
armed = Win32cr::System::Threading.setWaitableTimer(timer, pointerof(due), 0, callback, Pointer(Void).new(42_u64), 0)
Win32cr::System::Threading.sleepEx(2000_u32, 1)
check.call("SetWaitableTimer callback via LibC", armed != 0 && TimerCallback.argument == 42)
Fd.closeHandle(timer)

# Function filling a struct that contains a nested anonymous union.
info = uninitialized Win32cr::System::SystemInformation::SYSTEM_INFO
Win32cr::System::SystemInformation.getSystemInfo(pointerof(info))
check.call("GetSystemInfo reports processors", info.dwNumberOfProcessors > 0)
check.call("GetSystemInfo reports a page size", info.dwPageSize >= 4096)

# Enum-typed argument and a Flags enum value round trip.
check.call("THREAD_CREATION_FLAGS::CREATE_SUSPENDED value",
  Win32cr::System::Threading::THREAD_CREATION_FLAGS::THREAD_CREATE_SUSPENDED.value == 4_u32)

# Handles and buffers: anonymous pipe write/read through LibC.
read_side = Pointer(Void).null
write_side = Pointer(Void).null
created = Win32cr::System::Pipes.createPipe(pointerof(read_side), pointerof(write_side),
  Pointer(Win32cr::Security::SECURITY_ATTRIBUTES).null, 0_u32)
check.call("CreatePipe succeeds", created != 0)
if created != 0
  message = "generated bindings"
  written = 0_u32
  LibC.WriteFile(write_side, message.to_unsafe, message.bytesize, pointerof(written), nil)
  buffer = Bytes.new(64)
  read = 0_u32
  LibC.ReadFile(read_side, buffer.to_unsafe, buffer.size, pointerof(read), nil)
  check.call("pipe round trip", String.new(buffer[0, read]) == message)
  check.call("CloseHandle via LibC", Fd.closeHandle(read_side) != 0)
  Fd.closeHandle(write_side)
end

# Typed error constants; GetLastError forwards to LibC and converts the DWORD
# into the WIN32_ERROR enum.
Fd.setLastErrorEx(Fd::WIN32_ERROR::ERROR_PATH_NOT_FOUND, 0_u32)
check.call("SetLastErrorEx/GetLastError", Fd.getLastError == Fd::WIN32_ERROR::ERROR_PATH_NOT_FOUND)
# Registry open through LibC's opaque HKEY typedef and enum-typed access mask.
opened = Pointer(Void).null
status = SysReg.regOpenKeyExW(SysReg::HKEY_LOCAL_MACHINE, wide("SOFTWARE"), 0_u32, SysReg::REG_SAM_FLAGS::KEY_READ, pointerof(opened))
check.call("RegOpenKeyExW via LibC", status == Fd::WIN32_ERROR::NO_ERROR && !opened.null?)
check.call("RegCloseKey via LibC", SysReg.regCloseKey(opened) == Fd::WIN32_ERROR::NO_ERROR)

# Registry: a pointer-typed constant (HKEY), enum flags and an out-pointer to an enum.
check.call("HKEY_LOCAL_MACHINE is an HKEY pointer", SysReg::HKEY_LOCAL_MACHINE.address == 0xffffffff80000002_u64)
check.call("INVALID_HANDLE_VALUE is a HANDLE pointer", Fd::INVALID_HANDLE_VALUE.address == UInt64::MAX)
size = 0_u32
hr = SysReg.regGetValueW(SysReg::HKEY_LOCAL_MACHINE, wide("HARDWARE\\DESCRIPTION\\System"), wide("Identifier"),
  SysReg::REG_ROUTINE_FLAGS::RRF_RT_ANY, Pointer(SysReg::REG_VALUE_TYPE).null, Pointer(Void).null, pointerof(size))
check.call("RegGetValueW size query", hr.value == 0 && size > 0)

# COM: initialization, GUID parsing, a coclass CLSID constant and vtable calls.
# dwCoInit is a plain UInt32 in the metadata (AssociatedEnum COINIT); COINIT is Int32-based.
hr = SysCom.coInitializeEx(Pointer(Void).null, SysCom::COINIT::COINIT_APARTMENTTHREADED.value.to_u32)
check.call("CoInitializeEx", hr == Fd::S_OK)

clsid = Win32cr::UI::Shell::CLSID_FileOpenDialog
check.call("CLSID_FileOpenDialog constant", clsid.data1 == 0xdc1c5a9c_u32)

malloc = Pointer(Void).null
SysCom.coGetMalloc(1_u32, pointerof(malloc))
imalloc = malloc.as(SysCom::IMalloc*)
block = imalloc.value.alloc(imalloc, 100_u64)
check.call("IMalloc.Alloc via vtable", !block.null?)
check.call("IMalloc.GetSize via vtable", imalloc.value.get_size(imalloc, block) == 100_u64)
imalloc.value.free(imalloc, block)
imalloc.value.release(imalloc)

dialog = Pointer(Void).null
hr = SysCom.coCreateInstance(pointerof(clsid), Pointer(Void).null,
  SysCom::CLSCTX::CLSCTX_INPROC_SERVER, pointerof(Win32cr::UI::Shell::IFileOpenDialog::GUID), pointerof(dialog))
check.call("CoCreateInstance(FileOpenDialog)", hr == Fd::S_OK && !dialog.null?)
unless dialog.null?
  unknown = dialog.as(SysCom::IUnknown*)
  unknown.value.release(unknown)
end
SysCom.coUninitialize

puts failures == 0 ? "all checks passed" : "#{failures} check(s) failed"
exit(failures == 0 ? 0 : 1)
