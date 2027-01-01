## Ported test suite for qrcode (byte mode).
##
## Ground truth, in order of strength:
## 1. The crate's own unit-test vectors: Reed-Solomon remainders (ec.rs
##    test_poly_mod_1..3), codeword block interleaving (test_add_ec_simple /
##    test_add_ec_complex) and the byte-mode bit stream (bits.rs byte test).
## 2. Full-matrix bit-for-bit comparison for 15 cases (payloads x levels,
##    versions 1..40, forced versions, exact capacity fit, empty payload)
##    against tests/expected_qr.nim — generated from an independent
##    from-spec Python encoder that itself reproduces the crate's canvas.rs
##    unit vectors and the ISO/IEC 18004:2006 Annex I example matrix
##    bit-for-bit.
## 3. The crate's is_functional / max_allowed_errors vectors.
## 4. Invariants decoded back out of finished symbols (format-info BCH
##    round-trip, version-info round-trip, finder/timing/dark-module
##    shapes), capacity/block-table self-consistency, and version-selection
##    monotonicity.
import std/[syncio, assertions]
import qrcode
import expected_qr

var checks = 0

template ck(cond: bool) =
  assert cond
  inc checks

proc doCk(cond: bool; n: var int) =
  # ck for use inside procs (no global access there)
  assert cond
  inc n

proc levelOf(i: int): QrErrorLevel =
  cast[QrErrorLevel](i)

proc repeatA(n: int): string =
  result = ""
  for i in 0 ..< n:
    result.add "A"

# ---------------------------------------------------------------------------
# 1. Reed-Solomon remainder (the crate's ec.rs test_poly_mod_1..3)
# ---------------------------------------------------------------------------

proc doRsCheck(data: string; ecSize: int; expect: string; n: var int) =
  let got = qrRsCodewords(data, ecSize)
  if got != expect:
    echo "RS mismatch at ecSize " & $ecSize
  doCk(got == expect, n)

doRsCheck(" [\x0bx\xd1r\xdcMC@\xec\x11\xec\x11\xec\x11", 10,
    "\xc4#'w\xeb\xd7\xe7\xe2]\x17", checks)
doRsCheck(" [\x0bx\xd1r\xdcMC@\xec\x11\xec", 13,
    "\xa8H\x16R\xd96\x9c\x00.\x0f\xb4z\x10", checks)
doRsCheck("CUF\x86W&U\xc2w2\x06\x12\x06g&", 18,
    "\xd5\xc7\x0b-s\xf7\xf1\xdf\xe5\xf8\x9au\x9aoV\xa1o'", checks)

# ---------------------------------------------------------------------------
# 2. Block split + interleaving (the crate's ec.rs construct_codewords tests)
# ---------------------------------------------------------------------------

proc doCodewordsCheck(msg: string; version: int; level: QrErrorLevel;
    expBlocks: string; expEc: string; n: var int) =
  let (blocks, ec) = qrConstructCodewords(msg, version, level)
  if blocks != expBlocks:
    echo "codeword blocks mismatch at version " & $version
  if ec != expEc:
    echo "codeword ec mismatch at version " & $version
  doCk(blocks == expBlocks, n)
  doCk(ec == expEc, n)

# crate test_add_ec_simple: version 1, M, a single block
doCodewordsCheck(" [\x0bx\xd1r\xdcMC@\xec\x11\xec\x11\xec\x11", 1, qrMedium,
    " [\x0bx\xd1r\xdcMC@\xec\x11\xec\x11\xec\x11", "\xc4#'w\xeb\xd7\xe7\xe2]\x17",
    checks)
# crate test_add_ec_complex: version 5, Q, 2+2 blocks of two different sizes
doCodewordsCheck(
    "CUF\x86W&U\xc2w2\x06\x12\x06g&\xf6\xf6B\x07v\x86\xf2\x07&V\x16\xc6\xc7\x92\x06\xb6\xe6\xf7w2\x07v\x86W&R\x06\x86\x972\x07F\xf7vV\xc2\x06\x972\x10\xec\x11\xec\x11\xec\x11\xec",
    5, qrQuartile,
    "C\xf6\xb6FU\xf6\xe6\xf7FB\xf7v\x86\x07wVWv2\xc2&\x86\x07\x06U\xf2v\x97\xc2\x07\x862w&W\x102V&\xec\x06\x16R\x11\x12\xc6\x06\xec\x06\xc7\x86\x11g\x92\x97\xec&\x062\x11\x07\xec",
    "\xd5W\x94\xeb\xc7\xcct\x9f\x0b`\xb1\x05-<\xd4\xads\xcaL\x18\xf7\xb6\x85\x93\xf1|K;\xdf\x9d\xf2!\xe5\xc8\xeej\xf8\x86L(\x9a\x1b\xc3\xffu\x81\xe6\xac\x9a\xd1\xbdRo\x11\x0a\x02V\xa3l\x83\xa1\xa3\xf0 ox\xc0\xb2'\x85\x8d\xec",
    checks)

# ---------------------------------------------------------------------------
# 3. Byte-mode bit stream
# ---------------------------------------------------------------------------

# the crate's bits.rs byte test: mode 0100 + 8-bit count + 8 data bytes +
# terminator, then 0xEC/0x11 padding up to the 16 data codewords of v1-M
ck qrByteModeCodewords("\x12\x34\x56\x78\x9a\xbc\xde\xf0", 1, qrMedium) ==
    "\x40\x81\x23\x45\x67\x89\xab\xcd\xef\x00\xec\x11\xec\x11\xec\x11"
# exact capacity fit: 14 bytes at v1-M fill all 128 bits with the full
# terminator and no padding bytes at all
ck qrByteModeCodewords("0123456789ABCD", 1, qrMedium) ==
    "\x40\xe3\x03\x13\x23\x33\x43\x53\x63\x73\x83\x94\x14\x24\x34\x40"

# ---------------------------------------------------------------------------
# 4. Full-matrix ground truth (15 cases, bit-for-bit)
# ---------------------------------------------------------------------------

var builtCases = 0
var q = initQrCode("seed", qrLow)
for i in 0 ..< gtCases.len:
  let c = gtCases[i]
  let level = levelOf(c.level)
  var built = false
  if c.forced == 0:
    built = tryInitQrCode(c.payload, level, q)
  else:
    built = tryInitQrCodeWithVersion(c.payload, c.forced, level, q)
  if not built:
    echo "case " & $i & " failed to build"
  ck built
  ck qrVersion(q) == c.version
  ck qrSize(q) == c.width
  ck qrErrorCorrectionLevel(q) == level
  ck qrMaskPattern(q) == c.mask
  let m = qrMatrix(q)
  ck m.len == c.width
  var allRows = true
  for y in 0 ..< c.width:
    var row = ""
    for x in 0 ..< c.width:
      if m[y][x]:
        row.add '#'
      else:
        row.add '.'
    if row != c.matrix[y]:
      allRows = false
      echo "case " & $i & " (v" & $c.version & ") row " & $y & " mismatch"
  ck allRows
  inc builtCases
ck builtCases == gtCases.len

# ---------------------------------------------------------------------------
# 5. Structural invariants decoded back out of a version-10 symbol
# ---------------------------------------------------------------------------

proc checkFinder(m: seq[seq[bool]]; ox, oy: int; sepLeft, sepTop: bool;
    n: var int) =
  ## 7x7 finder pattern + light separator (an 8x8 block) at (ox, oy); the
  ## separator lies on the sides given by `sepLeft` / `sepTop` (facing the
  ## symbol interior).
  for j in 0 ..< 8:
    for i in 0 ..< 8:
      let isSep = (sepLeft and i == 0) or (not sepLeft and i == 7) or
          (sepTop and j == 0) or (not sepTop and j == 7)
      let fx = if sepLeft: i - 1 else: i
      let fy = if sepTop: j - 1 else: j
      var want: bool
      if isSep or fx < 0 or fy < 0 or fx > 6 or fy > 6:
        want = false                    # separator (or beyond the finder)
      elif fx == 0 or fx == 6 or fy == 0 or fy == 6:
        want = true                     # outer dark ring
      elif fx == 1 or fx == 5 or fy == 1 or fy == 5:
        want = false                    # light ring
      else:
        want = true                     # 3x3 center
      doCk(m[oy + j][ox + i] == want, n)

let big = initQrCode(gtCases[2].payload, levelOf(gtCases[2].level))
let bm = qrMatrix(big)
let bw = qrSize(big)
ck bw == 57
checkFinder(bm, 0, 0, false, false, checks)          # top-left
checkFinder(bm, bw - 8, 0, true, false, checks)      # top-right
checkFinder(bm, 0, bw - 8, false, true, checks)     # bottom-left
# timing patterns: dark on even coordinates between the finders
var timingOk = true
for x in 8 .. bw - 9:
  if bm[6][x] != (x mod 2 == 0):
    timingOk = false
  if bm[x][6] != (x mod 2 == 0):
    timingOk = false
ck timingOk
# the dark module at (8, width-8) is dark
ck bm[bw - 8][8]

proc readCoords(m: seq[seq[bool]]; w: int;
    coords: array[15, tuple[x, y: int]]): int =
  ## the 15 format-info bits, MSB first, read back from the symbol
  result = 0
  for k in 0 ..< 15:
    let (x, y) = coords[k]
    let xx = if x < 0: x + w else: x
    let yy = if y < 0: y + w else: y
    if m[yy][xx]:
      result = result or (1 shl (14 - k))

proc readVersionCoords(m: seq[seq[bool]]; w: int;
    coords: array[18, tuple[x, y: int]]): int =
  ## the 18 version-info bits, MSB first, read back from the symbol
  result = 0
  for k in 0 ..< 18:
    let (x, y) = coords[k]
    let xx = if x < 0: x + w else: x
    let yy = if y < 0: y + w else: y
    if m[yy][xx]:
      result = result or (1 shl (17 - k))

let fiMain = readCoords(bm, bw, formatCoordsMain)
let fiSide = readCoords(bm, bw, formatCoordsSide)
ck fiMain == fiSide
let fiVal = fiMain xor 0x5412
# BCH(15,5) syndrome over the whole 15-bit word must vanish
var rem = fiVal
for i in countdown(14, 10):
  if (rem and (1 shl i)) != 0:
    rem = rem xor (0x537 shl (i - 10))
ck rem == 0
let fiData = fiVal shr 10
ck levelOf((fiData shr 3) and 3 xor 1) == qrErrorCorrectionLevel(big)
ck (fiData and 7) == qrMaskPattern(big)
# version info (v >= 7): both 18-bit copies decode back to the table value
ck readVersionCoords(bm, bw, versionCoordsTr) ==
    versionInfoBits[qrVersion(big) - 7]
ck readVersionCoords(bm, bw, versionCoordsBl) ==
    versionInfoBits[qrVersion(big) - 7]

# ---------------------------------------------------------------------------
# 6. is_functional (the crate's canvas.rs is_functional vectors)
# ---------------------------------------------------------------------------

let qv1 = initQrCodeWithVersion("x", 1, qrLow)
ck qrIsFunctional(qv1, 0, 0)
ck qrIsFunctional(qv1, 10, 6)
ck not qrIsFunctional(qv1, 10, 5)
ck not qrIsFunctional(qv1, 14, 14)
ck qrIsFunctional(qv1, 6, 11)
ck not qrIsFunctional(qv1, 4, 11)
ck qrIsFunctional(qv1, 4, 13)
ck qrIsFunctional(qv1, 17, 7)
ck not qrIsFunctional(qv1, 17, 17)

let qv3 = initQrCodeWithVersion("x", 3, qrLow)
ck qrIsFunctional(qv3, 0, 0)
ck not qrIsFunctional(qv3, 25, 24)
ck qrIsFunctional(qv3, 24, 24)
ck not qrIsFunctional(qv3, 9, 25)
ck not qrIsFunctional(qv3, 20, 0)
ck qrIsFunctional(qv3, 21, 0)

let qv7 = initQrCodeWithVersion("x", 7, qrLow)
ck qrIsFunctional(qv7, 21, 4)
ck qrIsFunctional(qv7, 7, 21)
ck qrIsFunctional(qv7, 22, 22)
ck qrIsFunctional(qv7, 8, 8)
ck not qrIsFunctional(qv7, 19, 5)
ck not qrIsFunctional(qv7, 36, 3)
ck not qrIsFunctional(qv7, 4, 36)
ck qrIsFunctional(qv7, 38, 38)

# ---------------------------------------------------------------------------
# 7. Table self-consistency and max_allowed_errors (the crate's vectors)
# ---------------------------------------------------------------------------

# capacity == 8 * total data codewords, for every version x level
for v in 1 .. 40:
  for l in 0 .. 3:
    let t = dataBytesPerBlock[v - 1][l]
    ck dataCapacityBits[v - 1][l] == 8 * (t[0] * t[1] + t[2] * t[3])
    ck ecBytesPerBlock[v - 1][l] <= 30

proc maxErrsAt(payload: string; version: int; level: QrErrorLevel;
    n: var int): int =
  var q = initQrCode("seed", qrLow)
  doCk(tryInitQrCodeWithVersion(payload, version, level, q), n)
  result = qrMaxAllowedErrors(q)

# crate max_allowed_errors test vectors (versions forced like the crate's)
ck maxErrsAt("x", 1, qrLow, checks) == 2
ck maxErrsAt("x", 1, qrMedium, checks) == 4
ck maxErrsAt("x", 1, qrQuartile, checks) == 6
ck maxErrsAt("x", 1, qrHigh, checks) == 8
ck maxErrsAt(repeatA(14), 2, qrLow, checks) == 4
ck maxErrsAt(repeatA(14), 2, qrMedium, checks) == 8
ck maxErrsAt(repeatA(14), 2, qrQuartile, checks) == 11
ck maxErrsAt(repeatA(14), 2, qrHigh, checks) == 14
ck maxErrsAt(repeatA(24), 3, qrLow, checks) == 7
ck maxErrsAt(repeatA(24), 3, qrMedium, checks) == 13
ck maxErrsAt(repeatA(24), 3, qrQuartile, checks) == 18
ck maxErrsAt(repeatA(24), 3, qrHigh, checks) == 22
ck maxErrsAt(repeatA(34), 4, qrLow, checks) == 10
ck maxErrsAt(repeatA(34), 4, qrMedium, checks) == 18
ck maxErrsAt(repeatA(34), 4, qrQuartile, checks) == 26
ck maxErrsAt(repeatA(34), 4, qrHigh, checks) == 32

ck maxErrsAt(repeatA(qrMaxPayloadBytes(qrLow)), 40, qrLow, checks) == 375
ck maxErrsAt(repeatA(qrMaxPayloadBytes(qrMedium)), 40, qrMedium, checks) == 686
ck maxErrsAt(repeatA(qrMaxPayloadBytes(qrQuartile)), 40, qrQuartile, checks) == 1020
ck maxErrsAt(repeatA(qrMaxPayloadBytes(qrHigh)), 40, qrHigh, checks) == 1215

# ---------------------------------------------------------------------------
# 8. qrToString
# ---------------------------------------------------------------------------

let qHello = initQrCode(gtCases[0].payload, levelOf(gtCases[0].level))
var helloExpected = ""
for i in 0 ..< gtHelloStringRows.len:
  if i > 0:
    helloExpected.add "\n"
  helloExpected.add gtHelloStringRows[i]
if qrToString(qHello, 4) != helloExpected:
  echo "qrToString ground-truth mismatch"
ck qrToString(qHello, 4) == helloExpected

# structure: width + 2*quiet lines, each (width + 2*quiet) modules wide
proc modulesOf(line: string): int =
  # 6 bytes per dark module ("██" = two 3-byte block characters),
  # 2 bytes per light one ("  ")
  result = 0
  var j = 0
  while j < line.len:
    if line[j] == ' ':
      inc result
      j += 2
    else:
      inc result
      j += 6

proc countLines(s: string): int =
  result = 1
  for i in 0 ..< s.len:
    if s[i] == '\n':
      inc result

ck countLines(qrToString(qHello, 0)) == qrSize(qHello)
let s4 = qrToString(qHello, 4)
ck countLines(s4) == qrSize(qHello) + 8
var modsOk = true
var curLine = ""
for j in 0 ..< s4.len:
  if s4[j] == '\n':
    if modulesOf(curLine) != qrSize(qHello) + 8:
      modsOk = false
    curLine = ""
  else:
    curLine.add s4[j]
if curLine.len > 0:
  if modulesOf(curLine) != qrSize(qHello) + 8:
    modsOk = false
ck modsOk

# ---------------------------------------------------------------------------
# 9. Version selection, determinism, too-long payloads
# ---------------------------------------------------------------------------

let d1 = initQrCode("determinism", qrQuartile)
let d2 = initQrCode("determinism", qrQuartile)
ck qrToString(d1) == qrToString(d2)

# error-correction levels only ever grow the version for a fixed payload
let mono = "monotonicity check payload"
var lastV = 1
for l in 0 .. 3:
  let q = initQrCode(mono, levelOf(l))
  ck qrVersion(q) >= lastV
  lastV = qrVersion(q)
ck lastV == 4   # 26 bytes: v1 at L/M/Q, v2 at H (byte-mode capacities)

# capacity boundaries
ck qrMinVersion(14, qrMedium) == 1
ck qrMinVersion(15, qrMedium) == 2
ck qrMinVersion(119, qrHigh) == 10   # first 16-bit character-count version
ck qrMinVersion(120, qrHigh) == 11   # 980 > v10-H's 976-bit capacity
ck qrMinVersion(qrMaxPayloadBytes(qrLow), qrLow) == 40
ck qrMinVersion(qrMaxPayloadBytes(qrLow) + 1, qrLow) == 0
ck qrMaxPayloadBytes(qrLow) == 2953
ck qrMaxPayloadBytes(qrMedium) == 2331
ck qrMaxPayloadBytes(qrQuartile) == 1663
ck qrMaxPayloadBytes(qrHigh) == 1273

var q2 = initQrCode("seed", qrLow)
ck not tryInitQrCode(repeatA(qrMaxPayloadBytes(qrLow) + 1), qrLow, q2)
ck not tryInitQrCodeWithVersion("x", 0, qrLow, q2)
ck not tryInitQrCodeWithVersion("x", 41, qrLow, q2)
ck not tryInitQrCodeWithVersion(repeatA(15), 1, qrMedium, q2)
ck tryInitQrCode(repeatA(2953), qrLow, q2)
ck qrVersion(q2) == 40

echo "qrcode: " & $checks & " checks passed"
echo "qrcode: all tests passed"
