# winmd

Win32 API metadata bindings generator.

The generator supports:
- JSON metadata input (win32json-style)
- Native `.winmd` input via [`ecma335`](https://github.com/mjblack/ecma335)

## Installation

1. Add the dependency to your `shard.yml`:

   ```yaml
   dependencies:
     winmd:
       github: mjblack/winmd
   ```

2. Run `shards install`

## Usage

Run the command `bin\winmd.exe` from the shard itself or from your own shard.

Examples:

```bash
# Existing JSON-based flow
bin/winmd generate ./path/to/json ./out

# Native WinMD flow
bin/winmd generate --source-format winmd ./winmd/Windows.Win32.winmd ./out

# Several WinMD files, or a directory of them, as one library
bin/winmd generate --source-format winmd --module-name WinRT Windows.UI.winmd Windows.Foundation.winmd ./out
bin/winmd generate --source-format winmd --module-name WinRT C:/Windows/System32/WinMetadata ./out
```

The last path is the destination. It can be left out, and is then `win32cr`.

Both flows read the optional override files (`data_type_aliases.json`,
`dll_exceptions.json`, `dll_libraries.json`, `dll_architectures.json`,
`fun_exceptions.json`, `overrides.json`) from the current directory, so run the
generator from the directory that holds them. Examples live in
`examples/overrides`.

### How functions are called

A function is loaded from its DLL the first time it is called, so a program
needs no import libraries and starts even where a DLL or function is missing.
Calling a function that does not exist raises a `RuntimeError` that names it.
DLLs are looked for next to the program and in the system directory.

Programs built with `-Dwin32cr_link` link the import libraries instead. The flag
is named after the root module: with `--module-name WinRT` it is `win_rt_link`.

#### Advanced mode

Programs should call the methods of the modules. If you know what you are doing,
you can also call the C function itself, `C.Function`. That links the import
libraries of its module, with or without the flag, and you have to convert
callbacks and other arguments yourself. Functions without an import library only
have the method.

### Import libraries

When a program links, a DLL is linked through the import library with its name:
`kernel32.dll` through `kernel32.lib`. `dll_libraries.json` lists the DLLs and
functions for which that is wrong:

```json
{
  "winspool.drv": "winspool",
  "sechost": null,
  "api-ms-win-core-path-l1-1-0": "pathcch",
  "kernel32": { "LZClose": "lz32", "GetConsoleFontInfo": null }
}
```

- Names are lowercase, without `.dll` but with any other extension.
- With `null` there is no import library, and the functions are loaded even with
  the flag.
- An object lists single functions by their name in the metadata. `*` stands for
  the others, which otherwise use the library with the name of the DLL.
- API sets (`api-ms-*`, `ext-ms-*`) have no library with their name. One that is
  not listed is not linked, so its functions have to be in a library that the
  program links anyway.

The metadata sometimes names the wrong DLL, or not the name that the DLL
exports. `overrides.json` has two rules for that:

| `rule.type` | Effect |
|---|---|
| `dll` | The function is in the DLL `value` |
| `export_name` | The DLL exports the function as `value`; `#` and a number for one that is exported without a name |

```json
{
  "name": "GetConsoleKeyboardLayoutNameW",
  "namespace": "Win32cr::System::Console",
  "type": "function",
  "rule": {
    "description": "user32.dll does not export it",
    "type": "dll",
    "value": "kernel32"
  }
}
```

### Callbacks

Crystal passes a `Proc` to a C function as one argument, its address, but to
another `Proc` as two. A C function called through a `Proc` would find the
arguments after a callback in the wrong place, so there the callback is `Void*`:

- Functions and interface methods take the callback itself and convert it.
- In a function type, pass `callback.pointer`. A comment names the type of the
  callback. When the callback is the last parameter, the type is left as it is.
- A function of your own that receives a callback, such as the entry of a
  vtable, gets it back with `CallbackType.new(pointer, Pointer(Void).null)`.

A callback cannot be a closure. Functions and interface methods raise an
`ArgumentError` for one; `pointer` does not check.

Crystal also stores a `Proc` in an array as two pointers, so a struct field that
is an array of callbacks is an array of `Void*`. A comment names their type.

### Struct layouts

Windows packs some structs, so their fields sit closer together than Crystal
would place them. The generated types follow the metadata: a struct gets
`@[Packed]` where Windows has smaller gaps than Crystal, and unused bytes named
`@__packing_gap` where it has larger ones. Those bytes are not arguments of
`initialize`.

The metadata does not say which types the C headers align with
`DECLSPEC_ALIGN`; `WinMD::StructLayout::ALIGNMENTS` lists them.

### Architecture differences

The metadata does not always say that something only exists on some
architectures, or looks different there. Architectures are named as in the
metadata: `X86`, `X64` and `Arm64`.

`dll_architectures.json` lists DLLs that only exist on some architectures. They
are linked, and their functions declared, only there:

```json
{ "winhvemulation": ["X64"] }
```

`overrides.json` has three rules for single functions and structs:

| `rule.type` | For | Effect on `rule.architectures` |
|---|---|---|
| `architectures` | function | The function is declared only there |
| `referenced_type` | struct | The struct uses type `value` instead of `key` |
| `missing_field` | struct | The struct has no field named `key` |

```json
{
  "name": "WHV_PROCESSOR_FEATURES_BANKS",
  "namespace": "Win32cr::System::Hypervisor",
  "type": "struct",
  "rule": {
    "description": "Use the ARM64 features on ARM64",
    "type": "referenced_type",
    "architectures": ["Arm64"],
    "key": "WHV_X64_PROCESSOR_FEATURES",
    "value": "WHV_ARM64_PROCESSOR_FEATURES"
  }
}
```

A struct rule that no longer fits the metadata is skipped with a warning.

### WinMD input

With `--source-format winmd` the metadata is parsed by the
[`ecma335`](https://github.com/mjblack/ecma335) shard and converted, namespace by namespace, into
the same document shape that win32json produces. Everything downstream
(templates, overrides, aliases) is shared with the JSON flow, so the output is
laid out and named identically. Constants, enums, structs, unions (with nested
types and per-architecture variants), native typedefs, function pointers, COM
interfaces and functions are all imported.

Extra flags for this mode:

- `--dump-json DIR` writes the intermediate `<Api>.json` documents to `DIR`.
  They are useful for diffing against real win32json output or for debugging
  a conversion.
- `--associated-enums` types integer parameters and struct fields that carry
  an `AssociatedEnum` attribute as that enum. Current metadata declares these
  as plain integers; the flag reproduces the enum-typed signatures that older
  metadata (and win32json builds based on it) had.

Several `.winmd` files are imported as one API:

- Namespaces that the files share become one Crystal file.
- References to types in another file resolve. Structs and enums that none of
  the files define are written as `Void*`, which can have the wrong size, so
  the generator prints a warning with their namespaces. Add the files that
  define them.
- A type, function or constant that several files define is taken from the
  first one. The generator prints how many types that affects.

GUID-valued constants are emitted as `LibC::GUID` values, and `PROPERTYKEY` /
`DEVPROPKEY` constants as struct values, in addition to what the JSON flow
produces. Constants typed by a pointer typedef (`HKEY_LOCAL_MACHINE`,
`INVALID_HANDLE_VALUE`, `HWND_BROADCAST`, ...) are emitted as typed pointers,
e.g. `HKEY.new(0xffffffff80000002_u64)`, matching the casts in the C headers.

### Windows Runtime metadata

Metadata of the Windows Runtime (`Windows.UI`, `Windows.Foundation`, ...)
describes methods the way languages show them. The generator writes them the
way Windows expects them to be called:

- Every interface starts with the methods of `IInspectable`, and every method
  returns an `HRESULT` as `Int32`. A return value is written to a last
  parameter, `result`.
- An array is passed as two parameters, a length and a pointer.
- Strings (`HSTRING`), objects and delegates are `Void*`.
- Generic interfaces are generic in Crystal too, such as `IVector(T)`. Use
  `Void*` as `T` for strings and objects. Their `GUID` identifies the generic
  interface; `query_interface` needs the ID of the instantiation, which is in
  the Windows SDK headers.
- A delegate is an interface with one method, `invoke`. To handle an event,
  fill its vtable with functions of your own.

```crystal
port = 0
uri.value.get_Port(uri, pointerof(port)) # => 0 (S_OK)
```

`spec/fixtures/winrt_calls.cr` shows how to create objects, call them and
handle an event.

### Functions that Crystal's LibC already declares

A C function may only be declared once per program unless every declaration
has the same signature, so functions that Crystal's standard library already
declares in `lib LibC` (`GetLastError`, `CloseHandle`, `HeapAlloc`, ...) are
not declared again in the generated `lib C`. Their module-level wrappers are
still generated and forward to the stdlib declaration:

```crystal
# Forwards to `LibC.HeapAlloc`, which Crystal's standard library declares in `c/heapapi`.
def heapAlloc(hHeap : Win32cr::Foundation::HANDLE, dwFlags : Win32cr::System::Memory::HEAP_FLAGS, dwBytes : LibC::UIntPtrT) : Void*
  Win32cr::LibCBridge.ret(::LibC.HeapAlloc(Win32cr::LibCBridge.arg(hHeap, ::LibC::HANDLE), ...), Pointer(Void))
end
```

The two sides spell the same C types differently (a Flags enum vs `DWORD`,
`Win32cr::Foundation::FILETIME*` vs `LibC::FILETIME*`, `HKEY` vs the opaque
`LibC::HKEY`), so a generated `src/<lib>/libc_bridge.cr` converts each
argument to LibC's type and the result back. Files with such wrappers
`require` the stdlib file that declares the function (`c/heapapi`, ...).

The list of functions is not built into winmd. At generation time it asks the
`crystal` on `PATH` (or `WINMD_CRYSTAL`) for its stdlib location and default
target and parses every `fun` declared under `src/lib_c/<target>/` and
`src/crystal/system/<os>/`, so it always matches the compiler that will build
the bindings. `winmd libc` prints the names and `winmd libc --signatures` the
declarations. Where no compiler is available, `--libc-funs FILE` supplies the
names (one per line) instead; without signatures the wrappers of those
functions are commented out, as are those of names listed in
`fun_exceptions.json` (for functions your own code declares in `LibC`).

## Development

Build the CLI:

```bash
shards install --skip-postinstall
shards build
```

Run the specs:

```bash
crystal spec
```

The importer integration specs need `Windows.Win32.winmd`. Fetch the version
pinned in `winmd.version` into `winmd/` (or point `WINMD_FIXTURE` at a copy):

```bash
pwsh ./scripts/fetch-winmd.ps1
```

CI (`.github/workflows/ci.yml`) runs the specs on Windows and then
generates bindings from the pinned metadata and compiles a set of
representative namespaces.

### Releasing

Bump `version` in `shard.yml`, merge, then push a matching tag:

```bash
git tag -a v1.4.0 -m "winmd 1.4.0"
git push origin v1.4.0
```

The release workflow (`.github/workflows/release.yml`) checks that the tag
matches `shard.yml`, runs the specs, builds a static `winmd.exe`, and
publishes a GitHub release with `winmd-<version>-windows-x86_64.zip` (binary,
README, LICENSE, example override files) and its SHA-256. Run it manually
from the Actions tab with an existing tag to attach a binary to a release
that was created by hand.

## Contributing

1. Fork it (<https://github.com/mjblack/winmd/fork>)
2. Create your feature branch (`git checkout -b my-new-feature`)
3. Commit your changes (`git commit -am 'Add some feature'`)
4. Push to the branch (`git push origin my-new-feature`)
5. Create a new Pull Request

## Contributors

- [Matthew J. Black](https://github.com/mjblack) - creator and maintainer
