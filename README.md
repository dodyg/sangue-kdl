# sangue-kdl

A complete [KDL 2.0.0](https://kdl.dev/spec/) parser and canonical writer, written in [Blood](https://blood-lang.org) and verified with Blood 0.0.28.

`sangue-kdl` gives you a small, owned document tree, clear parse errors, a fast canonical writer, and a ready-to-use command-line tool. The library is pure Blood: no host capabilities, no FFI, and no external dependencies.

- **Reads and writes KDL 2.0.0** — comments, slashdash, type annotations, raw/multiline strings, numbers, Unicode identifiers, children blocks, and escaped whitespace.
- **Already checked against the official suite** — 243/243 valid cases and 95/95 invalid cases pass.
- **Pleasant AST** — nodes expose ordered arguments, sorted unique properties, decoded strings, canonical numbers, and children.
- **Typed errors** — every failure has a kind, byte offset, line/column, and readable message.
- **Pure library with a separate CLI** — the root package has `caps: []`; the CLI and examples are workspace members.

## Quick start

Add the library to your package manifest. While developing locally:

```blood
Package {
    name: "my-app"
    deps: [
        Dep { name: "sangue_kdl", source: .Path { path: "../sangue-kdl" } }
    ]
}
```

For a tagged Git release, use a Git source or:

```powershell
blood pkg add github:dodyg/sangue-kdl@v0.1.0 --name sangue_kdl
```

The library lives in namespace `sangue.kdl`:

```blood
namespace my_app

pub fn canonical(input: str) -> str fails { sangue.kdl.ParseError } {
    let doc = sangue.kdl.parse(input)?
    sangue.kdl.write(doc)
}
```

Parse bytes when the input might not be UTF-8:

```blood
let doc = sangue.kdl.parse_bytes(bytes)?
```

Inspect what you parsed:

```blood
let doc = sangue.kdl.parse(input)?

for node in doc.nodes {
    let name: str = node.name
    let args: u64 = node.arguments.len()
    let props: u64 = node.properties.len()
    let children: u64 = node.children.len()
    // ...
}
```

Values are an enum:

```blood
let value = node.arguments[0].value
match value {
    .String(text) => { /* decoded str */ }
    .Number(num) => { /* num.text is canonical KDL spelling */ }
    .Boolean(flag) => { /* bool */ }
    .Null => { /* #null */ }
}
```

Properties are already deduplicated (the rightmost duplicate wins) and sorted by key. Arguments keep their source order.

### Handling errors

`parse` and `parse_bytes` fail with `sangue.kdl.ParseError`:

```blood
pub fn describe(input: str) -> str {
    try {
        let doc = sangue.kdl.parse(input)?
        sangue.kdl.write(doc)
    } catch {
        e => "line ${e.line}, column ${e.column}: ${e.message}"
    }
}
```

An error has these fields:

| Field | Meaning |
|---|---|
| `kind` | `ErrorKind` such as `.InvalidUtf8`, `.InvalidNumber`, `.InvalidEscape`, `.UnterminatedString`, `.UnterminatedChildren` |
| `offset` | 0-based byte offset in the input |
| `line` | 1-based line number |
| `column` | 1-based Unicode scalar column |
| `message` | Human-readable diagnostic |

`ParseError` implements `std.Show`, so interpolation and `blood show` work nicely.

## Library API

Everything public is in namespace `sangue.kdl`.

```blood
pub const MAX_NESTING: u64 = 1024

pub fn parse(src: str) -> Document fails { ParseError }
pub fn parse_bytes(bytes: [u8]) -> Document fails { ParseError }
pub fn write(doc: Document) -> str
pub fn node_count(doc: Document) -> u64
pub fn tokenize(src: str) -> Vec<Token> fails { ParseError }
pub fn is_valid_identifier(s: str) -> bool
```

### Document tree

```blood
pub struct Document { pub nodes: Vec<Node> }

pub struct Node {
    pub type_annotation: Option<str>
    pub name: str
    pub arguments: Vec<TypedValue>
    pub properties: Vec<Property>
    pub children: Vec<Node>
}

pub struct Property { pub key: str, pub value: TypedValue }

pub struct TypedValue {
    pub type_annotation: Option<str>
    pub value: Value
}

pub enum Value {
    String(str)
    Number(Number)
    Boolean(bool)
    Null
}

pub struct Number {
    pub kind: NumberKind               // .Integer or .Float
    pub text: str                      // canonical KDL spelling
}
```

Numbers are kept as canonical text instead of being forced into `i64`/`f64`. That preserves arbitrary-size integers and huge exponents such as `1.23E+1000`. Radix integers are converted to decimal; floats keep their mantissa and get an uppercase `E` with an explicit exponent sign.

### Useful details

- `write(doc)` is infallible and produces canonical KDL: LF newlines, 4-space indentation, sorted/deduped properties, normalized numbers, and minimal string quoting.
- `node_count(doc)` counts every node recursively.
- `tokenize(src)` exposes the compact token stream (12-byte tokens with byte spans) if you build tooling around KDL.
- `parse_bytes` validates UTF-8 before parsing and reports `.InvalidUtf8` at the first malformed byte.
- Parsing stops at the first error; there is no error-recovery mode yet.
- Maximum children nesting is `MAX_NESTING = 1024`; deeper input returns a normal `ParseError`.

## Command-line tool

The CLI is a workspace member in `cli/`. Build it from the repository root:

```powershell
blood build sangue.kdl.cli.main -o .\sangue-kdl.exe
```

Then:

```powershell
# Print canonical KDL
.\sangue-kdl.exe canonical config.kdl

# Read from stdin instead
Get-Content config.kdl -Raw | .\sangue-kdl.exe canonical

# Parse only and print the node count
.\sangue-kdl.exe check config.kdl

# Benchmark parsing and writing
.\sangue-kdl.exe bench big-document.kdl 5
```

Commands:

| Command | Behavior |
|---|---|
| `canonical [PATH]` | Parse and print canonical KDL. Reads stdin when `PATH` is omitted. |
| `check [PATH]` | Parse only and print `ok <node-count>`. Reads stdin when `PATH` is omitted. |
| `bench <PATH> <ITERATIONS>` | Time parses and canonical writes; prints `parse_ns=... write_ns=... nodes=... bytes=...`. |
| `--help`, `-h`, `help` | Show usage. |
| `--version`, `-V` | Show `sangue-kdl 0.1.0`. |

Exit codes: `0` success, `1` invalid input or I/O failure, `2` usage error. Diagnostics go to stderr with the file (or `<stdin>`), line, column, and message.

## What canonical output looks like

```kdl
// input
package name="my-app" version="0.1.0" {
    dependencies { kdl "2.0.0" optional=#false }
}
```

```kdl
package name="my-app" version="0.1.0" {
    dependencies {
        kdl "2.0.0" optional=#false
    }
}
```

Canonical output removes comments and slashdash elements, sorts and deduplicates properties, quotes strings only when needed, normalizes numbers, and uses LF newlines. It is intended as a stable, readable default—not a comment-preserving formatter.

## Testing and verification

```powershell
blood check
blood lint
blood test
blood build sangue.kdl.cli.main -o .\sangue-kdl.exe
pwsh -File scripts\run-official-suite.ps1 -Exe .\sangue-kdl.exe
```

Or run the whole local gate, including the scoring suite and a benchmark when the reference files are available:

```powershell
pwsh -File scripts\verify.ps1
```

The official compatibility suite is not copied into this repository. Point the runner at a checkout of [kdl-org/kdl](https://github.com/kdl-org/kdl):

```powershell
pwsh -File scripts\run-official-suite.ps1 -Exe .\sangue-kdl.exe -SuiteDir C:\path\to\kdl\tests\test_cases
```

Current result on this machine with Blood 0.0.28: **338/338** (243 valid canonical comparisons, 95 invalid documents rejected).

## Project layout

```text
.
├── package.blood              pure library package (caps: [])
├── workspace.blood            workspace members: ., cli, examples
├── kdl.blood                  public AST, API, ParseError, MAX_NESTING
├── lexer.blood                validation + compact token stream
├── decode.blood               string decoding and number canonicalization
├── parser.blood               token-stream parser -> Document
├── writer.blood               canonical KDL writer
├── kdl_tests.blood            20 library tests
├── kdl_bench_tests.blood      micro-benchmarks for `blood bench`
├── blood-lint.json            Blood lint configuration
├── cli/                       command-line package (`sangue_kdl.cli`)
├── examples/                  runnable quickstart example
├── scripts/                   official-suite runner and local verify gate
├── docs/design.md             architecture, benchmarks, suite notes
├── AGENTS.md                  short guide for coding agents using this library
└── LICENSE                    MIT
```

## Compatibility and design

The implementation follows KDL 2.0.0, including all whitespace/newline forms, nested block comments, slashdash placement rules, raw and multi-line strings, whitespace escapes, disallowed literal code points, and the version marker. See [docs/design.md](docs/design.md) for the architecture, the two-approach swarm comparison, benchmark numbers, and detailed compatibility notes.

## License

MIT. See [LICENSE](LICENSE).
