# qrcode — port of Rust's `qrcode` crate (kennytm/qrcode-rust 0.15.0)

> Compiler: Nimony 6.0.0 (commit `a02d1c5c4`, 2026-12-29). Usage and API: [README.md](README.md).

QR code generation for byte-mode payloads: bit stream, Reed-Solomon error
correction over GF(256), block interleaving, matrix construction with
function patterns and zigzag data placement, and best-of-8 mask selection.

## What is ported

The crate's full normal-QR (version 1..40) pipeline, specialized to the
8-bit byte data mode:

- `initQrCode(payload, level)` / `tryInitQrCode`: byte-mode encoding (mode
  `0100`, 8/16-bit character count, terminator, `0xEC`/`0x11` padding),
  smallest-fitting version selection, and the whole pipeline:
- Reed-Solomon over GF(256) with the QR polynomial `0x11d`: generator
  polynomials computed on the fly (`qrRsCodewords` is the crate's
  `create_error_correction_code`), per-version block structure, data/EC
  interleaving (`qrConstructCodewords`).
- Matrix: finder patterns + separators, alignment patterns (version table),
  timing patterns, format info (BCH(15,5) `^ 0x5412`), version info
  (BCH(18,6) `0x1f25`), dark module, zigzag data placement skipping column 6,
  mask patterns 0..7, the crate's penalty rules and mask selection.
- Accessors and introspection: `qrMatrix`, `qrSize`, `qrVersion`,
  `qrMaskPattern`, `qrErrorCorrectionLevel`, `qrMaxAllowedErrors`
  (the crate's `max_allowed_errors`), `qrIsFunctional` (the crate's
  `canvas::is_functional`), `qrToString` (text rendering with a quiet zone).
- The crate's public `bits`/`ec` primitives: `qrByteModeCodewords`,
  `qrRsCodewords`, `qrConstructCodewords`, and the ISO 18004 spec tables
  (`dataCapacityBits`, `ecBytesPerBlock`, `dataBytesPerBlock`,
  `versionInfoBits`, `formatInfoBits`, alignment coordinates, GF tables).

## Deviations from the Rust crate

- Byte mode only. The crate's `QrCode::new` picks the optimal
  numeric/alphanumeric/byte/kanji segmentation (optimize.rs) — here every
  payload is encoded in 8-bit byte mode, which is always valid but less dense
  for digit-only or uppercase-only payloads. `initQrCode("01234567", qrMedium)`
  therefore yields the byte-mode matrix, not the crate's numeric-mode one.
- No Micro QR codes, ECI/FNC1/structured-append markers, or image/SVG/EPS
  rendering; `qrToString` covers the text form ('██' / two spaces per module).
- The crate returns `QrResult<T, QrError>`; following the workspace
  convention, `tryInitQrCode`/`tryInitQrCodeWithVersion` return `bool` with a
  `var QrCode` out-parameter, and `initQrCode`/`initQrCodeWithVersion` assert.
- The crate's penalty rules are reproduced exactly (N4 linear instead of the
  spec's stepped 5% buckets, N3 subtracting a fixed 360 for the finders), so
  the selected masks match the crate bit-for-bit; those rules are documented
  in qrcode.nim.
- The `GENERATOR_POLYNOMIALS` static table is not ported — generator
  polynomials are computed by polynomial multiplication over the ported
  `gfExp`/`gfLog` tables, which was verified byte-for-byte against the
  crate's table for every size.

## Tests

`tests/test_qrcode.nim` (725 checks) runs, in order of strength:

1. The crate's own unit-test vectors: RS remainders (ec.rs
   `test_poly_mod_1..3`), codeword interleaving (`test_add_ec_simple`,
   `test_add_ec_complex` with 2+2 mixed-size blocks), the byte-mode bit
   stream (bits.rs), `is_functional` and `max_allowed_errors` vectors.
2. Full-matrix bit-for-bit comparison against 15 ground-truth cases
   (`tests/expected_qr.nim`) — payloads x levels spanning versions 1..40,
   fixed versions, an exact-capacity fit, an empty payload and two
   version-40 symbols — generated from an independent from-spec Python
   encoder whose canvas/EC/placement/masking/penalty stages reproduce the
   crate's own canvas.rs unit vectors, and whose full pipeline reproduces
   the ISO/IEC 18004:2006 Annex I example matrix bit-for-bit.
3. Invariants decoded back out of finished symbols (format-info BCH
   round-trip, version-info round-trip, finder/timing/dark-module shapes)
   and capacity/block-table self-consistency.

Run with `nimble test`.
