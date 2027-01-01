# qrcode — QR generation for Nimony

![CI](https://github.com/NimCrates/qrcode/actions/workflows/ci.yml/badge.svg)

A **Nimony** port of the Rust [`qrcode`](https://crates.io/crates/qrcode) crate. Built for **Nimony 6.0.0**
(commit `a02d1c5c4`, 2026-12-29). See [status.md](status.md) for what is ported and how it differs.

## Installation

```sh
nimble install https://github.com/NimCrates/qrcode
# or, inside an Atlas workspace
atlas use https://github.com/NimCrates/qrcode
```

Then add the package to Nimony's search path: `nimony c -p:"$(nimble path qrcode)" app.nim`
(repeat `-p:` for each dependency).

## Dependencies

None.

## Development

```sh
nimble typecheck   # nimony check
nimble test        # test suite
nimble doctest     # run the examples below
nimble docs        # HTML docs in docs/
```

A port of the Rust `qrcode` crate (kennytm/qrcode-rust 0.15.0): encode a
byte payload into a finished QR symbol — bit stream, Reed-Solomon error
correction over GF(256), block interleaving, function patterns, zigzag data
placement, and best-of-8 mask selection — for all versions 1..40 and all
four error-correction levels, in 8-bit byte mode.

## Import

Each example imports what it needs — typically `import std/[syncio, assertions]`
for `echo`/`assert` plus `import qrcode`. Every ```nim block in this file is a
complete, runnable program; `nimble doctest` compiles and runs them all.

## API

| Symbol | Kind | Description |
|---|---|---|
| `QrErrorLevel` | enum | `qrLow`, `qrMedium`, `qrQuartile`, `qrHigh` (L/M/Q/H) |
| `QrCode` | object | A finished QR code symbol |
| `initQrCode(payload: string; level): QrCode` | proc | Smallest fitting version 1..40, asserts if too long |
| `tryInitQrCode(payload; level; q: var QrCode): bool` | proc | Soft failure for over-long payloads |
| `initQrCodeWithVersion(payload; version; level): QrCode` | proc | Fixed version, asserts if it does not fit |
| `tryInitQrCodeWithVersion(payload; version; level; q: var QrCode): bool` | proc | Soft failure for bad version/fit |
| `qrVersion(q): int` | proc | Version (1..40); size = 4*version + 17 |
| `qrErrorCorrectionLevel(q): QrErrorLevel` | proc | The level the code was built with |
| `qrSize(q): int` | proc | Modules per side (no quiet zone) |
| `qrMaskPattern(q): int` | proc | Selected mask pattern (0..7) |
| `qrMatrix(q): seq[seq[bool]]` | proc | Modules as rows of `true` = dark |
| `qrToString(q; quiet = 4): string` | proc | '██'/two-spaces rendering with a quiet zone |
| `qrMaxAllowedErrors(q): int` | proc | Tolerable wrong modules (crate's `max_allowed_errors`) |
| `qrIsFunctional(q; x, y: int): bool` | proc | Whether (x, y) is a function-pattern module |
| `qrMinVersion(payloadLen; level): int` | proc | Smallest fitting version, 0 = too long |
| `qrFitsVersion(payloadLen; version; level): bool` | proc | Capacity check for one version |
| `qrMaxPayloadBytes(level): int` | proc | Largest payload version 40 carries |
| `qrDataCapacityBits(version; level): int` | proc | Data capacity in bits |
| `qrByteModeCodewords(payload; version; level): string` | proc | Full data codeword bytes (crate's `Bits::into_bytes`) |
| `qrRsCodewords(data: string; ecSize: int): string` | proc | Reed-Solomon remainder (crate's `create_error_correction_code`) |
| `qrConstructCodewords(bits; version; level): tuple[blocks, ec: string]` | proc | Block split + interleave (crate's `construct_codewords`) |
| `dataCapacityBits`, `ecBytesPerBlock`, `dataBytesPerBlock`, `alignmentFlat`/`Counts`/`Offsets`, `versionInfoBits`, `formatInfoBits`, `gfExp`, `gfLog`, `formatCoordsMain`/`Side`, `versionCoordsBl`/`Tr` | const | The ISO/IEC 18004 spec tables (exported for introspection) |

## Example 1 — encode and inspect

```nim
import std/[syncio, assertions]
import qrcode

let q = initQrCode("HELLO WORLD", qrMedium)
assert qrVersion(q) == 1          # smallest fitting version for 11 bytes
assert qrSize(q) == 21            # 4 * version + 17 modules per side
assert qrMaxAllowedErrors(q) == 4 # level M of version 1
echo "version " & $qrVersion(q) & ", " & $qrSize(q) & "x" & $qrSize(q) &
  " modules, mask " & $qrMaskPattern(q)
# -> version 1, 21x21 modules, mask 3
```

## Example 2 — the module matrix and text rendering

```nim
import std/[syncio, assertions]
import qrcode

let q = initQrCode("https://example.com/", qrLow)
assert qrVersion(q) == 2 and qrSize(q) == 25

let m = qrMatrix(q)
# the top-left finder: dark outer ring, light ring, dark 3x3 center
assert m[0][0] and m[0][6] and m[6][0] and m[6][6]
assert not m[1][3] and not m[3][1]
assert m[2][2] and m[4][4]

echo qrToString(q, 2)  # '██' per dark module, two spaces per light one,
                        # quiet zone of 2 modules on every side
```

## Example 3 — error-correction levels

```nim
import std/[syncio, assertions]
import qrcode

let payload = "nimony qr demo"      # 14 bytes
var last = 1
for level in [qrLow, qrMedium, qrQuartile, qrHigh]:
  let q = initQrCode(payload, level)
  echo "level " & $ord(level) & ": version " & $qrVersion(q) &
    ", tolerates " & $qrMaxAllowedErrors(q) & " bad modules"
  assert qrVersion(q) >= last       # higher levels only ever need more room
  last = qrVersion(q)
assert last == 2                    # v1 at L and M, v2 at Q and H
# the largest payload version 40 can carry, per level:
assert qrMaxPayloadBytes(qrLow) == 2953
assert qrMaxPayloadBytes(qrHigh) == 1273
```

## Example 4 — payloads that do not fit

```nim
import std/[syncio, assertions]
import qrcode

var payload = ""
for i in 0 ..< qrMaxPayloadBytes(qrLow) + 1:   # 2954 bytes: beyond v40
  payload.add "A"
assert qrMinVersion(payload.len, qrLow) == 0    # no version fits

var q = initQrCode("seed", qrLow)
assert not tryInitQrCode(payload, qrLow, q)      # soft failure, q untouched
assert not tryInitQrCodeWithVersion("0123456789ABCDEFGH", 1, qrLow, q)  # 18 bytes
assert tryInitQrCode("nimony", qrHigh, q)       # small payloads are fine
assert qrVersion(q) == 1 and qrErrorCorrectionLevel(q) == qrHigh
echo "too-long payload rejected; 6-byte payload took version 1"
```

## Notes

- Byte mode only: payloads are always encoded as raw 8-bit data (mode
  `0100`). The crate's optimal numeric/alphanumeric/kanji segmentation,
  Micro QR codes and image renderers are not ported — see
  [status.md](status.md) for the full deviation list.
- The mask-selection penalty rules are the crate's own (N4 is linear
  instead of stepped 5% buckets; N3 subtracts a fixed 360 for the three
  finder patterns), so chosen masks match the crate bit-for-bit.
- `initQrCode` asserts on over-long payloads (the crate returns
  `Err(QrError::DataTooLong)`); use `tryInitQrCode` or pre-check with
  `qrMinVersion` for a soft failure. `tryInitQrCode` writes its result into
  a caller-initialized `var QrCode` (start from any `initQrCode` value).
- `qrToString` uses one text line per module row and two characters per
  module; a UTF-8-capable terminal is needed for the '██' blocks.

## Credits and license

Ported from [`qrcode`](https://crates.io/crates/qrcode); credit for the design belongs to its authors. The Nim port is by Ghazali.
License: `MIT OR Apache-2.0`. See [LICENSE](LICENSE).
