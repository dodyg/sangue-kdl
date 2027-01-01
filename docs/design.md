# Design and compatibility notes

This file holds the deeper implementation notes behind [README.md](../README.md); the README is the friendly quick start.

## Chosen design: lexer + token stream

`sangue-kdl` uses three clear phases:

1. **`lexer.blood`** validates the source and emits a compact `Vec<Token>`.
   Each `Token` is 12 bytes: `kind`, `spaced`, `start: u32`, `len: u32`.
   Structural tokens cover newlines, single-line comments, esclines,
   slashdash, punctuation, and EOF; atoms cover identifiers, quoted/raw/
   multi-line strings, numbers, and keywords. The lexer checks disallowed
   literal code points, BOM placement, identifier rules, escape syntax,
   raw-string delimiters, multi-line opening newlines, number boundaries, and
   nested block comments. Tokens carry spans, not copied lexemes.
2. **`parser.blood`** walks the token stream with recursive descent and builds
   the owned AST. It uses `spaced` and explicit `Escline` tokens to enforce
   node-space and line-space rules without backtracking. String and number
   tokens become decoded AST values only when they survive (slashdashed entries
   are validated but not decoded). Properties are deduplicated rightmost-wins
   and sorted by key.
3. **`writer.blood`** emits canonical KDL into a byte buffer using the same
   identifier rules and escaping rules as the parser, with four-space
   indentation and LF newlines.

This separation makes diagnostics specific (lexical vs grammatical), keeps
string/number syntax in one place per concept, and makes `tokenize` directly
testable. The costs are a temporary token stream and a second pass over decoded
spans compared with a single-pass parser.

## Two-approach swarm comparison

Two implementations were built independently in isolated worktrees and both
were verified against the official suite and Blood's check/lint/test/build
gates:

- **Variant A — direct single-pass recursive descent over byte offsets.** One
  cursor over the source, no token vector. Lower peak memory, smaller binary,
  simple structure, and a 512-level nesting guard. Slower canonical writer.
- **Variant B — explicit lexer + compact token stream + token-stream parser
  (selected).** Slightly faster parser, substantially faster writer, richer
  public API (`parse_bytes`, typed `ErrorKind`, `tokenize`, `Show` for errors),
  and more specific diagnostics. During integration it gained a
  `MAX_NESTING = 1024` guard so pathologically deep input fails cleanly.

Interleaved benchmark runs on this machine (Blood 0.0.25 at swarm time, optimized builds;
compact = 16,672,787 B / 426,042 nodes, full = 22,047,049 B / 675,736 nodes):

| Workload | A check median | B check median | A parse ms/iter | B parse ms/iter | A write ms/iter | B write ms/iter |
|---|---:|---:|---:|---:|---:|---:|
| `html-standard-compact.kdl` | 397.8 ms | 394.5 ms | 357.0 | 345.3 | 185.7 | 124.1 |
| `html-standard.kdl` | 563.0 ms | 563.1 ms | 527.5 | 505.9 | 312.0 | 178.6 |

`check` is end-to-end CLI parse + node count (median of 5 compact / 3 full
rounds). Parse and write are in-process `bench` totals divided by iterations.
The parser difference is small (and A's `bench` loop includes a full
`node_count` traversal while B uses an O(1) probe); B's writer is about
1.5-1.75x faster. B therefore has the better performance/tradeoff balance.
Adding the nesting guard did not change correctness or measurable speed.

Selected Variant B's own benchmark table (5 iterations after 1 warm-up for
compact, 3 for full; totals over all iterations):

| File | Bytes | Nodes | Tokens | parse_ns (observed) | write_ns (observed) |
|---|---:|---:|---:|---:|---:|
| `html-standard-compact.kdl` | 16,672,787 | 426,042 | 2,215,387 | 1.71-1.94 s | 0.61-0.65 s |
| `html-standard.kdl` | 22,047,049 | 675,736 | 3,351,276 | 2.45-2.65 s | 0.86-0.88 s |

Run-to-run variation was about ±5-10% for parse and ±5% for write. `parse_ns`
includes releasing each iteration's AST; `write_ns` includes allocating the
output string each iteration; both feed checksums to `std.u64.black_box`.
The same build was re-verified functionally under Blood 0.0.29. `blood bench`
microbenchmarks are hardware- and load-dependent: measured under Blood 0.0.28,
they took about 517 ns/iteration for parse and 641 ns/iteration for
parse+roundtrip, with 11.2 MiB peak RSS. Re-run `blood bench -k bench_` on the
current compiler for fresh numbers.

### Memory tradeoffs

Measured type sizes on this target (`std.mem.size_of`):

| Type | Bytes |
|---|---:|
| `Token` | 12 |
| `Node` | 120 |
| `Property` | 88 |
| `TypedValue` | 64 |
| `Value` | 40 |
| `Number` | 32 |
| `Option<str>` | 24 |

- The owned AST dominates: 426,042 nodes are about 51 MB of node headers alone
  before per-node vectors and strings (675,736 nodes are about 81 MB).
- The token stream adds 26.6 MB live for compact and 40.2 MB for full input
  while parsing. It is released when `parse` returns, though the allocator may
  retain pages.
- Peak working set was roughly 318 MB for compact `check` and 476 MB for full
  `check`; `bench` holds the warm-up AST alongside the current AST, reaching
  about 607 MB on compact input.
- Relative to the single-pass Variant A, B costs about 15% more peak working
  set. It avoids copying lexemes into tokens, and unescaped strings still take
  a single owned copy from the source.

## Numbers and strings

- Number scanning is shared by lexing and canonicalization. Decimal integers
  and floats are canonicalized as text, so huge values never lose digits.
  Radix integers take a checked `u64` fast path; overflow falls back to
  `std.bigint.BigInt`.
- Canonical numbers match the official expected output: radix integers become
  decimal, underscores disappear, leading zeros and `+` are removed, `-0`
  becomes `0`, exponents use uppercase `E` with an explicit sign, and keyword
  numbers stay `#inf`, `#-inf`, `#nan`.
- Multi-line strings normalize literal newlines to LF, resolve whitespace
  escapes, dedent using the closing line's exact code-point prefix, turn
  whitespace-only lines into empty lines, then resolve remaining escapes.
  This is the spec order: whitespace escapes -> dedent -> other escapes.
- The canonical writer emits unquoted identifiers whenever safe, otherwise
  quoted strings with minimal escapes (`\"`, `\\`, `\b`, `\f`, `\n`, `\r`,
  `\t`; other disallowed/control/newline scalars as `\u{...}`).

## Recursion and limits

- The parser recurses through children blocks (`parse_children_block` <->
  `parse_base_node`). `MAX_NESTING = 1024` is enforced in the parser and
  returns a normal `ParseError` (`children nesting is too deep`) instead of
  exhausting the native stack. Tests cover a 201-level valid document and
  rejection at `MAX_NESTING + 1`.
- The writer, `node_count`, and dropping a `Document` are recursive over the
  AST. Parsed documents are bounded by the parser limit, but a manually built
  AST deeper than 1024 could use more stack.
- Token spans are `u32`, so documents are limited to 4 GiB. Larger sources fail
  with a `Syntax` error before token allocation.
- Parsing stops at the first lexical or grammatical error; there is no error
  recovery mode.

## Official KDL 2.0 compatibility suite

The local suite runner verifies:

1. Every valid input exits 0 and matches `expected_kdl/<name>` byte-for-byte
   after normalizing the temporary checkout's CRLF expected files to LF.
2. Every `*_fail.kdl` input exits nonzero and writes a non-empty stderr
   diagnostic.
3. Stdin works for both `canonical` and `check`.

Result on this machine with Blood 0.0.29: **243/243 valid, 95/95 invalid, 338/338 total**.

### Suite observations

- **Expected files are CRLF in the Windows clone.** Git stores them with LF,
  but `core.autocrlf=true` checked them out as CRLF. The runner normalizes
  expected CRLF to LF; on an LF checkout the comparison is directly
  byte-for-byte.
- **Float formatting prose vs expected files.** `tests/README.md` says floats
  should use `E` notation, but `expected_kdl` keeps e.g. `15.7`, `10.0`, and
  `1.23E+1000` as written. This implementation follows `expected_kdl`, which
  KDL 2.0 explicitly permits by leaving number representation to
  implementations. Only exponent notation is normalized.
- **Raw-string cut semantics.** `#"""#` is a multi-line raw opener requiring a
  newline, not a single-line raw string containing a quote.
- **Slashdash child ordering.** The grammar's order — entries, slashdashed
  children, optional real children block, slashdashed children — is enforced.
- All 95 failures report the expected category: numbers, identifiers, escapes,
  disallowed code points, strings, slashdash/type placement, or
  children/terminator structure.
- No suite case was found to contradict the KDL 2.0 full grammar.

## Error quality

`ParseError` carries a kind, byte offset, 1-based line and scalar column, and a
human-readable message. Examples from the official failure cases:

- `node 0n` -> `1:7: invalid character after number` (`InvalidNumber`)
- `node .1` -> `1:6: identifier cannot start with '.' followed by a digit` (`InvalidIdentifier`)
- `node false=1` -> `keyword-like identifiers must be written as ...`
- `node "\u{D800}"` -> `invalid unicode escape: not a Unicode scalar value`
- `node #"""#` -> `multi-line raw string must begin with a newline`
- `unicode_lre_fail.kdl` -> `disallowed literal code point U+202a in KDL document`
- `unterminated_empty_node_fail.kdl` -> `unterminated children block: expected '}'`
- `slashdash_before_children_end_fail.kdl` -> `expected a node after '/-'`
