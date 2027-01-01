## qrcode — a port of the Rust `qrcode` crate (kennytm/qrcode-rust)
## to Nimony: QR code generation for byte-mode payloads.
##
## The public entry point is `initQrCode(payload, level)`, which picks the
## smallest version 1..40 that fits the payload (in 8-bit byte mode) at the
## given error-correction level, runs the whole ISO/IEC 18004:2006 pipeline
## (bit stream -> Reed-Solomon over GF(256) -> interleaved blocks -> function
## patterns + zigzag data placement -> best-of-8 mask by penalty score) and
## returns the finished symbol.
##
## Port notes:
## - Byte mode only: every payload is encoded as raw 8-bit data (mode 0100).
##   The crate's optimal numeric/alphanumeric/kanji segmentation, Micro QR
##   codes, ECI/FNC1/structured-append markers and image renderers are out of
##   scope (see status.md).
## - Error handling follows the workspace convention of a bool-returning
##   `try*` constructor next to an asserting one: the crate returns
##   `Err(QrError::DataTooLong)`, here `tryInitQrCode` returns `false` and
##   `initQrCode` asserts.
## - The mask-selection penalty rules are the crate's own (they differ
##   slightly from the standard: N4 is linear instead of stepped 5% buckets,
##   and N3 unconditionally subtracts 360 for the three finder patterns), so
##   chosen masks match the crate bit-for-bit.
import std/assertions

# ---------------------------------------------------------------------------
# ISO/IEC 18004:2006 constant tables
# ---------------------------------------------------------------------------
# Every table below was mechanically extracted from the crate's source and
# verified by first-principles recomputation (GF(256) arithmetic, BCH(15,5)/
# BCH(18,6) codes, capacity = 8 * data codewords); tests/test_qrcode.nim
# keeps the capacity/block tables self-consistent at runtime.

const
  ## Total data-capacity bits per version (1..40) x [L, M, Q, H].
  ## ISO 18004 6.4.10 Table 7. Equals 8 * total data codewords.
  dataCapacityBits*: array[40, array[4, int]] = [
    [152, 128, 104, 72], [272, 224, 176, 128], [440, 352, 272, 208],
    [640, 512, 384, 288], [864, 688, 496, 368], [1088, 864, 608, 480],
    [1248, 992, 704, 528], [1552, 1232, 880, 688], [1856, 1456, 1056, 800],
    [2192, 1728, 1232, 976], [2592, 2032, 1440, 1120], [2960, 2320, 1648, 1264],
    [3424, 2672, 1952, 1440], [3688, 2920, 2088, 1576], [4184, 3320, 2360, 1784],
    [4712, 3624, 2600, 2024], [5176, 4056, 2936, 2264], [5768, 4504, 3176, 2504],
    [6360, 5016, 3560, 2728], [6888, 5352, 3880, 3080], [7456, 5712, 4096, 3248],
    [8048, 6256, 4544, 3536], [8752, 6880, 4912, 3712], [9392, 7312, 5312, 4112],
    [10208, 8000, 5744, 4304], [10960, 8496, 6032, 4768], [11744, 9024, 6464, 5024],
    [12248, 9544, 6968, 5288], [13048, 10136, 7288, 5608], [13880, 10984, 7880, 5960],
    [14744, 11640, 8264, 6344], [15640, 12328, 8920, 6760], [16568, 13048, 9368, 7208],
    [17528, 13800, 9848, 7688], [18448, 14496, 10288, 7888], [19472, 15312, 10832, 8432],
    [20528, 15936, 11408, 8768], [21616, 16816, 12016, 9136], [22496, 17728, 12656, 9776],
    [23648, 18672, 13328, 10208],
  ]

  ## Error-correction codewords per block per version x level.
  ## ISO 18004 6.5.1 Table 9 (EC codewords per block).
  ecBytesPerBlock*: array[40, array[4, int]] = [
    [7, 10, 13, 17], [10, 16, 22, 28], [15, 26, 18, 22], [20, 18, 26, 16],
    [26, 24, 18, 22], [18, 16, 24, 28], [20, 18, 18, 26], [24, 22, 22, 26],
    [30, 22, 20, 24], [18, 26, 24, 28], [20, 30, 28, 24], [24, 22, 26, 28],
    [26, 22, 24, 22], [30, 24, 20, 24], [22, 24, 30, 24], [24, 28, 24, 30],
    [28, 28, 28, 28], [30, 26, 28, 28], [28, 26, 26, 26], [28, 26, 30, 28],
    [28, 26, 28, 30], [28, 28, 30, 24], [30, 28, 30, 30], [30, 28, 30, 30],
    [26, 28, 30, 30], [28, 28, 28, 30], [30, 28, 30, 30], [30, 28, 30, 30],
    [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30],
    [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30],
    [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30], [30, 28, 30, 30],
  ]

  ## (block-1 size, block-1 count, block-2 size, block-2 count) of the data
  ## codewords per version x level. ISO 18004 6.5.1 Table 9.
  dataBytesPerBlock*: array[40, array[4, array[4, int]]] = [
    [[19, 1, 0, 0], [16, 1, 0, 0], [13, 1, 0, 0], [9, 1, 0, 0]],
    [[34, 1, 0, 0], [28, 1, 0, 0], [22, 1, 0, 0], [16, 1, 0, 0]],
    [[55, 1, 0, 0], [44, 1, 0, 0], [17, 2, 0, 0], [13, 2, 0, 0]],
    [[80, 1, 0, 0], [32, 2, 0, 0], [24, 2, 0, 0], [9, 4, 0, 0]],
    [[108, 1, 0, 0], [43, 2, 0, 0], [15, 2, 16, 2], [11, 2, 12, 2]],
    [[68, 2, 0, 0], [27, 4, 0, 0], [19, 4, 0, 0], [15, 4, 0, 0]],
    [[78, 2, 0, 0], [31, 4, 0, 0], [14, 2, 15, 4], [13, 4, 14, 1]],
    [[97, 2, 0, 0], [38, 2, 39, 2], [18, 4, 19, 2], [14, 4, 15, 2]],
    [[116, 2, 0, 0], [36, 3, 37, 2], [16, 4, 17, 4], [12, 4, 13, 4]],
    [[68, 2, 69, 2], [43, 4, 44, 1], [19, 6, 20, 2], [15, 6, 16, 2]],
    [[81, 4, 0, 0], [50, 1, 51, 4], [22, 4, 23, 4], [12, 3, 13, 8]],
    [[92, 2, 93, 2], [36, 6, 37, 2], [20, 4, 21, 6], [14, 7, 15, 4]],
    [[107, 4, 0, 0], [37, 8, 38, 1], [20, 8, 21, 4], [11, 12, 12, 4]],
    [[115, 3, 116, 1], [40, 4, 41, 5], [16, 11, 17, 5], [12, 11, 13, 5]],
    [[87, 5, 88, 1], [41, 5, 42, 5], [24, 5, 25, 7], [12, 11, 13, 7]],
    [[98, 5, 99, 1], [45, 7, 46, 3], [19, 15, 20, 2], [15, 3, 16, 13]],
    [[107, 1, 108, 5], [46, 10, 47, 1], [22, 1, 23, 15], [14, 2, 15, 17]],
    [[120, 5, 121, 1], [43, 9, 44, 4], [22, 17, 23, 1], [14, 2, 15, 19]],
    [[113, 3, 114, 4], [44, 3, 45, 11], [21, 17, 22, 4], [13, 9, 14, 16]],
    [[107, 3, 108, 5], [41, 3, 42, 13], [24, 15, 25, 5], [15, 15, 16, 10]],
    [[116, 4, 117, 4], [42, 17, 0, 0], [22, 17, 23, 6], [16, 19, 17, 6]],
    [[111, 2, 112, 7], [46, 17, 0, 0], [24, 7, 25, 16], [13, 34, 0, 0]],
    [[121, 4, 122, 5], [47, 4, 48, 14], [24, 11, 25, 14], [15, 16, 16, 14]],
    [[117, 6, 118, 4], [45, 6, 46, 14], [24, 11, 25, 16], [16, 30, 17, 2]],
    [[106, 8, 107, 4], [47, 8, 48, 13], [24, 7, 25, 22], [15, 22, 16, 13]],
    [[114, 10, 115, 2], [46, 19, 47, 4], [22, 28, 23, 6], [16, 33, 17, 4]],
    [[122, 8, 123, 4], [45, 22, 46, 3], [23, 8, 24, 26], [15, 12, 16, 28]],
    [[117, 3, 118, 10], [45, 3, 46, 23], [24, 4, 25, 31], [15, 11, 16, 31]],
    [[116, 7, 117, 7], [45, 21, 46, 7], [23, 1, 24, 37], [15, 19, 16, 26]],
    [[115, 5, 116, 10], [47, 19, 48, 10], [24, 15, 25, 25], [15, 23, 16, 25]],
    [[115, 13, 116, 3], [46, 2, 47, 29], [24, 42, 25, 1], [15, 23, 16, 28]],
    [[115, 17, 0, 0], [46, 10, 47, 23], [24, 10, 25, 35], [15, 19, 16, 35]],
    [[115, 17, 116, 1], [46, 14, 47, 21], [24, 29, 25, 19], [15, 11, 16, 46]],
    [[115, 13, 116, 6], [46, 14, 47, 23], [24, 44, 25, 7], [16, 59, 17, 1]],
    [[121, 12, 122, 7], [47, 12, 48, 26], [24, 39, 25, 14], [15, 22, 16, 41]],
    [[121, 6, 122, 14], [47, 6, 48, 34], [24, 46, 25, 10], [15, 2, 16, 64]],
    [[122, 17, 123, 4], [46, 29, 47, 14], [24, 49, 25, 10], [15, 24, 16, 46]],
    [[122, 4, 123, 18], [46, 13, 47, 32], [24, 48, 25, 14], [15, 42, 16, 32]],
    [[117, 20, 118, 4], [47, 40, 48, 7], [24, 43, 25, 22], [15, 10, 16, 67]],
    [[118, 19, 119, 6], [47, 18, 48, 31], [24, 34, 25, 34], [15, 20, 16, 61]],
  ]

  ## Alignment-pattern center coordinates for versions 7..40, flattened:
  ## row i is alignmentFlat[offsets[i] ..< offsets[i]+counts[i]].
  alignmentFlat*: array[168, int] = [
    6, 22, 38, 6, 24, 42, 6, 26, 46, 6, 28, 50, 6, 30, 54, 6, 32, 58, 6, 34, 62, 6, 26, 46, 66, 6, 26, 48, 70, 6, 26, 50, 74, 6, 30, 54, 78, 6, 30, 56, 82, 6, 30, 58, 86, 6, 34, 62, 90, 6, 28, 50, 72, 94, 6, 26, 50, 74, 98, 6, 30, 54, 78, 102, 6, 28, 54, 80, 106, 6, 32, 58, 84, 110, 6, 30, 58, 86, 114, 6, 34, 62, 90, 118, 6, 26, 50, 74, 98, 122, 6, 30, 54, 78, 102, 126, 6, 26, 52, 78, 104, 130, 6, 30, 56, 82, 108, 134, 6, 34, 60, 86, 112, 138, 6, 30, 58, 86, 114, 142, 6, 34, 62, 90, 118, 146, 6, 30, 54, 78, 102, 126, 150, 6, 24, 50, 76, 102, 128, 154, 6, 28, 54, 80, 106, 132, 158, 6, 32, 58, 84, 110, 136, 162, 6, 26, 54, 82, 110, 138, 166, 6, 30, 58, 86, 114, 142, 170,
  ]
  alignmentCounts*: array[34, int] = [3, 3, 3, 3, 3, 3, 3, 4, 4, 4, 4, 4, 4, 4, 5, 5, 5, 5, 5, 5, 5, 6, 6, 6, 6, 6, 6, 6, 7, 7, 7, 7, 7, 7]
  alignmentOffsets*: array[34, int] = [0, 3, 6, 9, 12, 15, 18, 21, 25, 29, 33, 37, 41, 45, 49, 54, 59, 64, 69, 74, 79, 84, 90, 96, 102, 108, 114, 120, 126, 133, 140, 147, 154, 161]

  ## 18-bit version information (BCH(18,6), g = 0x1f25) for versions 7..40
  ## — index 0 is version 7.
  versionInfoBits*: array[34, int] = [
    0x07c94, 0x085bc, 0x09a99, 0x0a4d3, 0x0bbf6, 0x0c762,
    0x0d847, 0x0e60d, 0x0f928, 0x10b78, 0x1145d, 0x12a17,
    0x13532, 0x149a6, 0x15683, 0x168c9, 0x177ec, 0x18ec4,
    0x191e1, 0x1afab, 0x1b08e, 0x1cc1a, 0x1d33f, 0x1ed75,
    0x1f250, 0x209d5, 0x216f0, 0x228ba, 0x2379f, 0x24b0b,
    0x2542e, 0x26a64, 0x27541, 0x28c69,
  ]

  ## 15-bit format information (BCH(15,5) ^ 0x5412), indexed by
  ## ((ecLevel xor 1) shl 3) or maskPattern.
  formatInfoBits*: array[32, int] = [
    0x5412, 0x5125, 0x5e7c, 0x5b4b, 0x45f9, 0x40ce, 0x4f97, 0x4aa0,
    0x77c4, 0x72f3, 0x7daa, 0x789d, 0x662f, 0x6318, 0x6c41, 0x6976,
    0x1689, 0x13be, 0x1ce7, 0x19d0, 0x0762, 0x0255, 0x0d0c, 0x083b,
    0x355f, 0x3068, 0x3f31, 0x3a06, 0x24b4, 0x2183, 0x2eda, 0x2bed,
  ]

  ## GF(256) with the QR polynomial 0x11d: gfExp[i] = 2^i mod 0x11d
  ## (with gfExp[255] == gfExp[0]).
  gfExp*: array[256, uint8] = [
    1, 2, 4, 8, 16, 32, 64, 128, 29, 58, 116, 232, 205, 135, 19, 38,
    76, 152, 45, 90, 180, 117, 234, 201, 143, 3, 6, 12, 24, 48, 96, 192,
    157, 39, 78, 156, 37, 74, 148, 53, 106, 212, 181, 119, 238, 193, 159, 35,
    70, 140, 5, 10, 20, 40, 80, 160, 93, 186, 105, 210, 185, 111, 222, 161,
    95, 190, 97, 194, 153, 47, 94, 188, 101, 202, 137, 15, 30, 60, 120, 240,
    253, 231, 211, 187, 107, 214, 177, 127, 254, 225, 223, 163, 91, 182, 113, 226,
    217, 175, 67, 134, 17, 34, 68, 136, 13, 26, 52, 104, 208, 189, 103, 206,
    129, 31, 62, 124, 248, 237, 199, 147, 59, 118, 236, 197, 151, 51, 102, 204,
    133, 23, 46, 92, 184, 109, 218, 169, 79, 158, 33, 66, 132, 21, 42, 84,
    168, 77, 154, 41, 82, 164, 85, 170, 73, 146, 57, 114, 228, 213, 183, 115,
    230, 209, 191, 99, 198, 145, 63, 126, 252, 229, 215, 179, 123, 246, 241, 255,
    227, 219, 171, 75, 150, 49, 98, 196, 149, 55, 110, 220, 165, 87, 174, 65,
    130, 25, 50, 100, 200, 141, 7, 14, 28, 56, 112, 224, 221, 167, 83, 166,
    81, 162, 89, 178, 121, 242, 249, 239, 195, 155, 43, 86, 172, 69, 138, 9,
    18, 36, 72, 144, 61, 122, 244, 245, 247, 243, 251, 235, 203, 139, 11, 22,
    44, 88, 176, 125, 250, 233, 207, 131, 27, 54, 108, 216, 173, 71, 142, 1,
  ]

  ## gfLog[i] = discrete log of i base 2 (gfLog[0] is an unused sentinel).
  gfLog*: array[256, uint8] = [
    255, 0, 1, 25, 2, 50, 26, 198, 3, 223, 51, 238, 27, 104, 199, 75,
    4, 100, 224, 14, 52, 141, 239, 129, 28, 193, 105, 248, 200, 8, 76, 113,
    5, 138, 101, 47, 225, 36, 15, 33, 53, 147, 142, 218, 240, 18, 130, 69,
    29, 181, 194, 125, 106, 39, 249, 185, 201, 154, 9, 120, 77, 228, 114, 166,
    6, 191, 139, 98, 102, 221, 48, 253, 226, 152, 37, 179, 16, 145, 34, 136,
    54, 208, 148, 206, 143, 150, 219, 189, 241, 210, 19, 92, 131, 56, 70, 64,
    30, 66, 182, 163, 195, 72, 126, 110, 107, 58, 40, 84, 250, 133, 186, 61,
    202, 94, 155, 159, 10, 21, 121, 43, 78, 212, 229, 172, 115, 243, 167, 87,
    7, 112, 192, 247, 140, 128, 99, 13, 103, 74, 222, 237, 49, 197, 254, 24,
    227, 165, 153, 119, 38, 184, 180, 124, 17, 68, 146, 217, 35, 32, 137, 46,
    55, 63, 209, 91, 149, 188, 207, 205, 144, 135, 151, 178, 220, 252, 190, 97,
    242, 86, 211, 171, 20, 42, 93, 158, 132, 60, 57, 83, 71, 109, 65, 162,
    31, 45, 67, 216, 183, 123, 164, 118, 196, 23, 73, 236, 127, 12, 111, 246,
    108, 161, 59, 82, 41, 157, 85, 170, 251, 96, 134, 177, 187, 204, 62, 90,
    203, 89, 95, 176, 156, 169, 160, 81, 11, 245, 22, 235, 122, 117, 44, 215,
    79, 174, 213, 233, 230, 231, 173, 232, 116, 214, 244, 234, 168, 80, 88, 175,
  ]

  ## Format-info module coordinates, MSB first; negative values wrap around
  ## from the opposite edge (canvas.rs FORMAT_INFO_COORDS_QR_*).
  formatCoordsMain*: array[15, tuple[x, y: int]] = [
    (0, 8), (1, 8), (2, 8), (3, 8), (4, 8), (5, 8), (7, 8), (8, 8),
    (8, 7), (8, 5), (8, 4), (8, 3), (8, 2), (8, 1), (8, 0)]

  formatCoordsSide*: array[15, tuple[x, y: int]] = [
    (8, -1), (8, -2), (8, -3), (8, -4), (8, -5), (8, -6), (8, -7),
    (-8, 8), (-7, 8), (-6, 8), (-5, 8), (-4, 8), (-3, 8), (-2, 8), (-1, 8)]

  ## Version-info module coordinates (v >= 7), MSB first (canvas.rs
  ## VERSION_INFO_COORDS_BL / _TR).
  versionCoordsBl*: array[18, tuple[x, y: int]] = [
    (5, -9), (5, -10), (5, -11), (4, -9), (4, -10), (4, -11),
    (3, -9), (3, -10), (3, -11), (2, -9), (2, -10), (2, -11),
    (1, -9), (1, -10), (1, -11), (0, -9), (0, -10), (0, -11)]

  versionCoordsTr*: array[18, tuple[x, y: int]] = [
    (-9, 5), (-10, 5), (-11, 5), (-9, 4), (-10, 4), (-11, 4),
    (-9, 3), (-10, 3), (-11, 3), (-9, 2), (-10, 2), (-11, 2),
    (-9, 1), (-10, 1), (-11, 1), (-9, 0), (-10, 0), (-11, 0)]

# ---------------------------------------------------------------------------
# Types
# ---------------------------------------------------------------------------

type
  QrErrorLevel* {.pure.} = enum
    ## Error-correction level: how much of the symbol may be damaged while
    ## the data stays recoverable.
    qrLow = 0        ## L — allows up to 7% wrong blocks (crate's EcLevel::L)
    qrMedium = 1      ## M — up to 15% (the crate's default)
    qrQuartile = 2   ## Q — up to 25%
    qrHigh = 3       ## H — up to 30%

  QrCode* = object
    ## A finished QR code symbol.
    content: seq[bool]    ## modules row-major; true = dark
    versionNum: int       ## 1..40
    ecLevel: QrErrorLevel
    moduleCount: int      ## modules per side = 4*version + 17
    maskNum: int          ## chosen mask pattern, 0..7

proc qrVersion*(q: QrCode): int =
  ## The QR code version (1..40); size = 4*version + 17 modules.
  q.versionNum

proc qrErrorCorrectionLevel*(q: QrCode): QrErrorLevel =
  ## The error-correction level this code was built with.
  q.ecLevel

proc qrSize*(q: QrCode): int =
  ## Number of modules per side (the quiet zone is not included).
  q.moduleCount

proc qrMaskPattern*(q: QrCode): int =
  ## The mask pattern (0..7) selected while building this code.
  q.maskNum

proc qrMatrix*(q: QrCode): seq[seq[bool]] =
  ## The symbol as a matrix of modules: `true` = dark, row 0 = top row.
  result = newSeq[seq[bool]]()
  for y in 0 ..< q.moduleCount:
    var row = newSeq[bool]()
    for x in 0 ..< q.moduleCount:
      row.add q.content[y * q.moduleCount + x]
    result.add row

# ---------------------------------------------------------------------------
# GF(256) arithmetic (poly 0x11d) and Reed-Solomon
# ---------------------------------------------------------------------------

proc gfMul(a, b: int): int =
  if a == 0 or b == 0:
    return 0
  result = int(gfExp[(int(gfLog[a]) + int(gfLog[b])) mod 255])

proc generatorLogs(ecSize: int): seq[int] =
  ## Log coefficients (bar the leading 1) of
  ## (x - a^0)(x - a^1)...(x - a^(ecSize-1)) — the RS generator polynomial.
  var coeffs = newSeq[int]()
  coeffs.add 1
  for i in 0 ..< ecSize:
    let root = int(gfExp[i])
    var newC = newSeq[int](coeffs.len + 1)
    for k in 0 ..< coeffs.len:
      newC[k] = newC[k] xor coeffs[k]                       # c * x
      newC[k + 1] = newC[k + 1] xor gfMul(coeffs[k], root)  # c * root
    coeffs = newC
  result = newSeq[int](ecSize)
  for k in 0 ..< ecSize:
    result[k] = int(gfLog[coeffs[k + 1]])

proc createErrorCorrectionCode(data: seq[uint8]; ecSize: int): seq[uint8] =
  ## Port of the crate's `ec::create_error_correction_code`: the
  ## Reed-Solomon remainder of the data polynomial divided by the generator
  ## polynomial of degree `ecSize`.
  let n = data.len
  var res = newSeq[uint8](n + ecSize)
  for i in 0 ..< n:
    res[i] = data[i]
  let genLogs = generatorLogs(ecSize)
  for i in 0 ..< n:
    let lead = int(res[i])
    if lead == 0:
      continue
    let logLead = int(gfLog[lead])
    for k in 0 ..< ecSize:
      let u = int(res[i + 1 + k]) xor int(gfExp[(genLogs[k] + logLead) mod 255])
      res[i + 1 + k] = cast[uint8](u)
  var rem = newSeq[uint8](ecSize)
  for i in 0 ..< ecSize:
    rem[i] = res[n + i]
  result = rem

proc toBytes(s: string): seq[uint8] =
  result = newSeq[uint8](s.len)
  for i in 0 ..< s.len:
    result[i] = cast[uint8](ord(s[i]))

proc toStr(b: seq[uint8]): string =
  result = ""
  for i in 0 ..< b.len:
    result.add chr(int(b[i]))

proc qrRsCodewords*(data: string; ecSize: int): string =
  ## The Reed-Solomon error-correction codewords (raw bytes) of `data` for a
  ## generator polynomial with `ecSize` codewords. Port of the crate's public
  ## `ec::create_error_correction_code`.
  result = toStr(createErrorCorrectionCode(toBytes(data), ecSize))

# ---------------------------------------------------------------------------
# Codeword construction: block split + interleaving
# ---------------------------------------------------------------------------

proc interleave(blocks: seq[seq[uint8]]): seq[uint8] =
  ## Round-robin the first, second, ... codeword of every block (blocks are
  ## ordered with the longest last); port of the crate's `ec::interleave`.
  result = newSeq[uint8]()
  if blocks.len == 0:
    return
  var longest = 0
  for b in blocks:
    if b.len > longest:
      longest = b.len
  for i in 0 ..< longest:
    for b in blocks:
      if i < b.len:
        result.add b[i]

proc constructCodewords(rawbits: seq[uint8]; version: int;
    level: QrErrorLevel): tuple[blocks: seq[uint8], ec: seq[uint8]] =
  ## Port of the crate's `ec::construct_codewords`: split the data codewords
  ## into blocks, compute each block's RS remainder, interleave both.
  let t = dataBytesPerBlock[version - 1][ord(level)]
  let ecSize = ecBytesPerBlock[version - 1][ord(level)]
  var blocks = newSeq[seq[uint8]]()
  var pos = 0
  for i in 0 ..< t[1]:
    var blk = newSeq[uint8]()
    for j in 0 ..< t[0]:
      blk.add rawbits[pos]
      inc pos
    blocks.add blk
  for i in 0 ..< t[3]:
    var blk = newSeq[uint8]()
    for j in 0 ..< t[2]:
      blk.add rawbits[pos]
      inc pos
    blocks.add blk
  var ecs = newSeq[seq[uint8]]()
  for blk in blocks:
    ecs.add createErrorCorrectionCode(blk, ecSize)
  result = (interleave(blocks), interleave(ecs))

proc qrConstructCodewords*(bits: string; version: int;
    level: QrErrorLevel): tuple[blocks: string, ec: string] =
  ## Like the crate's public `ec::construct_codewords`: `bits` must hold
  ## exactly the version's data capacity in codeword bytes; the result is
  ## the interleaved data codewords and the interleaved error-correction
  ## codewords, both as raw byte strings.
  let r = constructCodewords(toBytes(bits), version, level)
  result = (toStr(r.blocks), toStr(r.ec))

# ---------------------------------------------------------------------------
# Byte-mode bit stream
# ---------------------------------------------------------------------------

proc qrDataCapacityBits*(version: int; level: QrErrorLevel): int =
  ## Total data capacity in bits for a version (1..40) and level.
  dataCapacityBits[version - 1][ord(level)]

proc qrFitsVersion*(payloadLen: int; version: int; level: QrErrorLevel): bool =
  ## Whether `payloadLen` bytes fit into `version` at `level` in byte mode
  ## (mode indicator + character count + payload, terminator included).
  let countBits = if version <= 9: 8 else: 16
  result = 4 + countBits + 8 * payloadLen <=
      dataCapacityBits[version - 1][ord(level)]

proc qrMinVersion*(payloadLen: int; level: QrErrorLevel): int =
  ## The smallest version (1..40) that fits the payload in byte mode, or 0
  ## if the payload is too long even for version 40.
  result = 0
  for v in 1 .. 40:
    if qrFitsVersion(payloadLen, v, level):
      return v

proc qrMaxPayloadBytes*(level: QrErrorLevel): int =
  ## The largest byte-mode payload that version 40 can carry at this level.
  (dataCapacityBits[39][ord(level)] - 4 - 16) div 8

proc encodeByteBits(payload: string; version: int;
    level: QrErrorLevel): seq[uint8] =
  ## The byte-mode bit stream: mode 0100, character count, payload bytes,
  ## up to four terminator bits, bit padding to a byte boundary, then the
  ## 0xEC/0x11 alternating pad bytes up to the full data capacity.
  let capacityBits = dataCapacityBits[version - 1][ord(level)]
  let countBits = if version <= 9: 8 else: 16
  var bits = newSeq[bool]()
  bits.add false       # mode indicator 0100, MSB first
  bits.add true
  bits.add false
  bits.add false
  for j in countdown(countBits - 1, 0):
    bits.add ((payload.len shr j) and 1) == 1
  for i in 0 ..< payload.len:
    let b = ord(payload[i])
    for j in countdown(7, 0):
      bits.add ((b shr j) and 1) == 1
  # terminator (<= 4 zero bits) and byte-boundary padding
  let room = capacityBits - bits.len
  let term = if room < 4: room else: 4
  for i in 0 ..< term:
    bits.add false
  while (bits.len and 7) != 0:
    bits.add false
  # alternating pad bytes 0xEC / 0x11
  var padIdx = 0
  while bits.len < capacityBits:
    let padByte = if (padIdx and 1) == 0: 0xEC else: 0x11
    for j in countdown(7, 0):
      bits.add ((padByte shr j) and 1) == 1
    inc padIdx
  # pack to bytes, MSB first
  result = newSeq[uint8](bits.len div 8)
  for i in 0 ..< result.len:
    var v = 0
    for j in 0 ..< 8:
      if bits[i * 8 + j]:
        v = v or (1 shl (7 - j))
    result[i] = cast[uint8](v)

proc qrByteModeCodewords*(payload: string; version: int;
    level: QrErrorLevel): string =
  ## The full data codeword bytes for a byte-mode payload at a version:
  ## mode indicator, character count, payload, terminator and 0xEC/0x11
  ## padding up to the version's data capacity (the crate's
  ## `Bits::into_bytes` after `push_byte_data` + `push_terminator`).
  result = toStr(encodeByteBits(payload, version, level))

# ---------------------------------------------------------------------------
# Canvas
# ---------------------------------------------------------------------------

const
  modEmpty = 0'i8    # not yet assigned
  modULight = 1'i8   # data codeword bit 0 (before masking)
  modUDark = 2'i8    # data codeword bit 1 (before masking)
  modMLight = 3'i8   # masked module, light
  modMDark = 4'i8    # masked module, dark
  modFLight = 5'i8   # function pattern module, light
  modFDark = 6'i8    # function pattern module, dark

type
  Canvas = object
    width: int
    version: int
    level: QrErrorLevel
    m: seq[int8]
    maskNum: int

proc isDarkVal(v: int8): bool =
  v == modUDark or v == modMDark or v == modFDark

proc wrapCoord(v, width: int): int =
  if v < 0: v + width else: v

proc modIndex(x, y, width: int): int =
  wrapCoord(y, width) * width + wrapCoord(x, width)

proc newCanvas(version: int; level: QrErrorLevel): Canvas =
  let w = 4 * version + 17
  Canvas(width: w, version: version, level: level,
         m: newSeq[int8](w * w), maskNum: 0)

proc put(c: var Canvas; x, y: int; v: int8) =
  c.m[modIndex(x, y, c.width)] = v

proc iabs(v: int): int =
  if v < 0: -v else: v

# --- finder patterns -------------------------------------------------------

proc drawFinderAt(c: var Canvas; cx, cy: int) =
  ## 7x7 finder + 1-module light separator (an 8x8 block) at center (cx, cy).
  let dxLeft = if cx >= 0: -3 else: -4
  let dxRight = if cx >= 0: 4 else: 3
  let dyTop = if cy >= 0: -3 else: -4
  let dyBottom = if cy >= 0: 4 else: 3
  for j in dyTop .. dyBottom:
    for i in dxLeft .. dxRight:
      let color =
        if iabs(i) == 4 or iabs(j) == 4:
          modFLight
        elif iabs(i) == 3 or iabs(j) == 3:
          modFDark
        elif iabs(i) == 2 or iabs(j) == 2:
          modFLight
        else:
          modFDark
      put(c, cx + i, cy + j, color)

proc drawFinders(c: var Canvas) =
  ## The three finders at the top-left, top-right and bottom-left corners;
  ## negative centers wrap around from the opposite edge (the crate draws
  ## (-4, 3) and (3, -4)), so the 8x8 blocks extend inwards.
  drawFinderAt(c, 3, 3)
  drawFinderAt(c, -4, 3)
  drawFinderAt(c, 3, -4)

# --- alignment patterns ----------------------------------------------------

proc drawAlignmentAt(c: var Canvas; cx, cy: int) =
  ## 5x5 alignment pattern centered at (cx, cy); skipped if it would overlap
  ## another function pattern (the center is not empty).
  if c.m[modIndex(cx, cy, c.width)] != modEmpty:
    return
  for j in -2 .. 2:
    for i in -2 .. 2:
      let color =
        if iabs(i) == 2 or iabs(j) == 2 or (i == 0 and j == 0):
          modFDark
        else:
          modFLight
      put(c, cx + i, cy + j, color)

proc drawAlignments(c: var Canvas) =
  let v = c.version
  if v == 1:
    return
  if v <= 6:
    drawAlignmentAt(c, c.width - 7, c.width - 7)
    return
  let offs = alignmentOffsets[v - 7]
  let cnt = alignmentCounts[v - 7]
  for i in 0 ..< cnt:
    for j in 0 ..< cnt:
      drawAlignmentAt(c, alignmentFlat[offs + i], alignmentFlat[offs + j])

# --- timing patterns -------------------------------------------------------

proc drawTiming(c: var Canvas) =
  ## Row 6 / column 6, alternating dark on even coordinates.
  for x in 8 .. c.width - 9:
    put(c, x, 6, if (x and 1) == 0: modFDark else: modFLight)
    put(c, 6, x, if (x and 1) == 0: modFDark else: modFLight)

# --- format & version info -------------------------------------------------

proc drawNumber(c: var Canvas; number, bits: int;
    coords: openArray[tuple[x, y: int]]) =
  ## Draw a big-endian number with dark bits for 1s (function modules),
  ## consuming one coordinate per bit, MSB first.
  var maskBit = 1 shl (bits - 1)
  for i in 0 ..< coords.len:
    let (x, y) = coords[i]
    put(c, x, y, if (number and maskBit) != 0: modFDark else: modFLight)
    maskBit = maskBit shr 1

proc reserveFormatArea(c: var Canvas) =
  ## Reserve the format-info area as light modules plus the dark module.
  for i in 0 ..< formatCoordsMain.len:
    let (x, y) = formatCoordsMain[i]
    put(c, x, y, modFLight)
  for i in 0 ..< formatCoordsSide.len:
    let (x, y) = formatCoordsSide[i]
    put(c, x, y, modFLight)
  put(c, 8, -8, modFDark)

proc drawVersionInfo(c: var Canvas) =
  ## The two 18-bit version information blocks (v >= 7 only).
  if c.version < 7:
    return
  let vi = versionInfoBits[c.version - 7]
  drawNumber(c, vi, 18, versionCoordsBl)
  drawNumber(c, vi, 18, versionCoordsTr)

proc drawFunctional(c: var Canvas) =
  ## All function patterns: finders, alignment patterns, format-info
  ## reservation + dark module, timing, version info.
  drawFinders(c)
  drawAlignments(c)
  reserveFormatArea(c)
  drawTiming(c)
  drawVersionInfo(c)

# --- zigzag data placement -------------------------------------------------

proc dataCoords(width: int): seq[tuple[x, y: int]] =
  ## Placement order of the data modules: two-column strips from the right,
  ## alternating upward/downward, skipping the timing column 6
  ## (ISO 18004 8.8.7; matches the crate's DataModuleIter exactly).
  result = newSeq[tuple[x, y: int]]()
  var right = width - 1
  while right >= 1:
    if right == 6:
      right = 5
    let upward = ((right + 1) and 2) == 0
    for vert in 0 ..< width:
      let y = if upward: width - 1 - vert else: vert
      result.add (right, y)
      result.add (right - 1, y)
    right = right - 2

proc drawData(c: var Canvas; data, ec: seq[uint8]) =
  ## Place the interleaved data + error-correction codeword bits into the
  ## empty modules, in placement order; bits for functional modules are
  ## deferred to the next empty module, exactly like the crate.
  let total = (data.len + ec.len) * 8
  var bitIdx = 0
  let coords = dataCoords(c.width)
  for i in 0 ..< coords.len:
    if bitIdx >= total:
      break
    let (x, y) = coords[i]
    let mi = modIndex(x, y, c.width)
    if c.m[mi] != modEmpty:
      continue
    let byteIdx = bitIdx div 8
    let b = if byteIdx < data.len: int(data[byteIdx]) else: int(ec[byteIdx - data.len])
    let dark = ((b shr (7 - (bitIdx and 7))) and 1) == 1
    c.m[mi] = if dark: modUDark else: modULight
    inc bitIdx

# --- masking ---------------------------------------------------------------

proc maskValue(mask, x, y: int): bool =
  ## The eight QR mask conditions (crate's mask_functions).
  case mask
  of 0:
    (x + y) mod 2 == 0
  of 1:
    y mod 2 == 0
  of 2:
    x mod 3 == 0
  of 3:
    (x + y) mod 3 == 0
  of 4:
    ((y div 2) + (x div 3)) mod 2 == 0
  of 5:
    (x * y mod 2) + (x * y mod 3) == 0
  of 6:
    ((x * y mod 2) + (x * y mod 3)) mod 2 == 0
  else:
    ((x + y) mod 2 + (x * y) mod 3) mod 2 == 0

proc drawFormatInfo(c: var Canvas; mask: int) =
  ## The two 15-bit format info copies (level + mask, BCH(15,5) ^ 0x5412)
  ## and the dark module.
  let fi = formatInfoBits[((ord(c.level) xor 1) shl 3) or mask]
  drawNumber(c, fi, 15, formatCoordsMain)
  drawNumber(c, fi, 15, formatCoordsSide)
  put(c, 8, -8, modFDark)

proc applyMask(c: var Canvas; mask: int) =
  ## Mask every data module (invert where the mask condition holds);
  ## function patterns stay unmasked; leftover empty modules take the mask
  ## color itself; then draw the format info for (level, mask).
  for y in 0 ..< c.width:
    for x in 0 ..< c.width:
      let i = y * c.width + x
      let v = c.m[i]
      if v == modULight or v == modUDark:
        let dark = (v == modUDark) xor maskValue(mask, x, y)
        c.m[i] = if dark: modMDark else: modMLight
      elif v == modEmpty:
        c.m[i] = if maskValue(mask, x, y): modMDark else: modMLight
  drawFormatInfo(c, mask)
  c.maskNum = mask

# --- penalty scores (the crate's rules) ------------------------------------

proc penaltyAdjacent(c: Canvas; horizontal: bool): int =
  ## N1: every run of >= 5 same-color modules in a row/column scores
  ## runLength - 2.
  let w = c.width
  var total = 0
  for i in 0 ..< w:
    var prev = false
    var havePrev = false
    var run = 0
    for j in 0 ..< w:
      let v = if horizontal:
          isDarkVal(c.m[modIndex(j, i, w)])
        else:
          isDarkVal(c.m[modIndex(i, j, w)])
      if havePrev and v == prev:
        inc run
      else:
        if havePrev and run >= 5:
          total += run - 2
        prev = v
        havePrev = true
        run = 1
    if run >= 5:
      total += run - 2
  total

proc penaltyBlock(c: Canvas): int =
  ## N2: 3 points per 2x2 block of same-colored modules.
  let w = c.width
  var total = 0
  for y in 0 ..< w - 1:
    for x in 0 ..< w - 1:
      let a = isDarkVal(c.m[y * w + x])
      if a == isDarkVal(c.m[y * w + x + 1]) and
          a == isDarkVal(c.m[(y + 1) * w + x]) and
          a == isDarkVal(c.m[(y + 1) * w + x + 1]):
        total += 3
  total

proc penaltyFinder(c: Canvas; horizontal: bool): int =
  ## N3 (crate variant): 40 points per 1:1:3:1:1 dark/light pattern with four
  ## light modules on at least one side, minus 360 for the three finders.
  let w = c.width
  var total = 0
  for i in 0 ..< w:
    for j in 0 ..< w - 6:
      var matched = true
      var k = 0
      while matched and k < 7:
        let dark = if horizontal:
            isDarkVal(c.m[modIndex(j + k, i, w)])
          else:
            isDarkVal(c.m[modIndex(i, j + k, w)])
        if dark != (k == 0 or k == 2 or k == 3 or k == 4 or k == 6):
          matched = false
        inc k
      if not matched:
        continue
      # four light modules before or after the pattern (edge counts as light)
      var leftDark = false
      var k2 = j - 4
      while k2 < j:
        if k2 >= 0 and k2 < w:
          let d = if horizontal: isDarkVal(c.m[modIndex(k2, i, w)])
                  else: isDarkVal(c.m[modIndex(i, k2, w)])
          if d:
            leftDark = true
        inc k2
      var rightDark = false
      k2 = j + 7
      while k2 < j + 11:
        if k2 >= 0 and k2 < w:
          let d = if horizontal: isDarkVal(c.m[modIndex(k2, i, w)])
                  else: isDarkVal(c.m[modIndex(i, k2, w)])
          if d:
            rightDark = true
        inc k2
      if not leftDark or not rightDark:
        total += 40
  total - 360

proc penaltyBalance(c: Canvas): int =
  ## N4 (crate variant, linear): |dark*200/total - 100|.
  let w = c.width
  var dark = 0
  for i in 0 ..< c.m.len:
    if isDarkVal(c.m[i]):
      inc dark
  let ratio = dark * 200 div (w * w)
  iabs(ratio - 100)

proc totalPenalty(c: Canvas): int =
  penaltyAdjacent(c, true) + penaltyAdjacent(c, false) +
      penaltyBlock(c) + penaltyFinder(c, true) + penaltyFinder(c, false) +
      penaltyBalance(c)

proc applyBestMask(c: var Canvas) =
  ## Try all eight masks; keep the first one with the lowest total penalty.
  var bestMask = 0
  var bestScore = 0
  for mask in 0 .. 7:
    var cand = c
    applyMask(cand, mask)
    let s = totalPenalty(cand)
    if mask == 0 or s < bestScore:
      bestScore = s
      bestMask = mask
  applyMask(c, bestMask)

# ---------------------------------------------------------------------------
# Assembly
# ---------------------------------------------------------------------------

proc buildQrCode(payload: string; version: int; level: QrErrorLevel): QrCode =
  let bits = encodeByteBits(payload, version, level)
  let cw = constructCodewords(bits, version, level)
  var c = newCanvas(version, level)
  drawFunctional(c)
  drawData(c, cw.blocks, cw.ec)
  applyBestMask(c)
  var content = newSeq[bool](c.width * c.width)
  for i in 0 ..< content.len:
    content[i] = isDarkVal(c.m[i])
  result = QrCode(content: content, versionNum: version, ecLevel: level,
      moduleCount: c.width, maskNum: c.maskNum)

proc tryInitQrCodeWithVersion*(payload: string; version: int;
    level: QrErrorLevel; q: var QrCode): bool =
  ## Build the code for a fixed `version` (1..40); `false` if the version is
  ## out of range or the payload does not fit it (the crate's
  ## `QrError::DataTooLong`). On failure `q` is left unchanged.
  if version < 1 or version > 40:
    return false
  if not qrFitsVersion(payload.len, version, level):
    return false
  q = buildQrCode(payload, version, level)
  result = true

proc initQrCodeWithVersion*(payload: string; version: int;
    level: QrErrorLevel): QrCode =
  ## Build the code for a fixed `version` (1..40). Asserts if the version is
  ## out of range or the payload does not fit it (the crate's `with_version`
  ## plus `unwrap` on `QrError::DataTooLong`).
  assert version >= 1 and version <= 40 and
      qrFitsVersion(payload.len, version, level),
      "qrcode: data too long for version " & $version
  result = buildQrCode(payload, version, level)

proc tryInitQrCode*(payload: string; level: QrErrorLevel; q: var QrCode): bool =
  ## Build the code in the smallest fitting version; `false` if the payload
  ## is too long for even version 40 (the crate's `QrError::DataTooLong`).
  let v = qrMinVersion(payload.len, level)
  if v == 0:
    return false
  q = buildQrCode(payload, v, level)
  result = true

proc initQrCode*(payload: string; level: QrErrorLevel): QrCode =
  ## Build a QR code for `payload` (raw bytes, 8-bit byte mode) at `level`,
  ## automatically choosing the smallest version 1..40 that fits. Asserts if
  ## the payload is too long for version 40 — check with `qrMinVersion` or
  ## use `tryInitQrCode` for a soft failure.
  let v = qrMinVersion(payload.len, level)
  assert v > 0, "qrcode: data too long for version 40 at this level"
  result = buildQrCode(payload, v, level)

# ---------------------------------------------------------------------------
# Introspection
# ---------------------------------------------------------------------------

proc qrMaxAllowedErrors*(q: QrCode): int =
  ## The maximum number of wrong modules the code tolerates before the data
  ## becomes corrupted (the crate's `max_allowed_errors`).
  let v = q.versionNum
  let l = ord(q.ecLevel)
  let p =
    if v == 1 and l == 0:
      3
    elif (v == 2 and l == 0) or (v == 1 and l == 1):
      2
    elif v == 1 or (v == 3 and l == 0):
      1
    else:
      0
  let t = dataBytesPerBlock[v - 1][l]
  let ecBytes = (t[1] + t[3]) * ecBytesPerBlock[v - 1][l]
  (ecBytes - p) div 2

proc qrIsFunctional*(q: QrCode; x, y: int): bool =
  ## Whether the module at (x, y) belongs to a function pattern (finder,
  ## separator, timing, alignment, format/version info, dark module).
  ## Port of the crate's `canvas::is_functional`; panics-style bounds are
  ## the caller's responsibility like in the crate.
  let w = q.moduleCount
  let v = q.versionNum
  if x == 6 or y == 6 or (x < 9 and y < 9) or (x < 9 and y >= w - 8) or
      (x >= w - 8 and y < 9):
    return true
  if v == 1:
    return false
  if v <= 6:
    return iabs(w - 7 - x) <= 2 and iabs(w - 7 - y) <= 2
  let offs = alignmentOffsets[v - 7]
  let cnt = alignmentCounts[v - 7]
  let last = cnt - 1
  for i in 0 ..< cnt:
    for j in 0 ..< cnt:
      if (i == 0 and (j == 0 or j == last)) or (i == last and j == 0):
        continue
      if iabs(alignmentFlat[offs + i] - x) <= 2 and
          iabs(alignmentFlat[offs + j] - y) <= 2:
        return true
  result = false

# ---------------------------------------------------------------------------
# Rendering
# ---------------------------------------------------------------------------

proc qrToString*(q: QrCode; quiet = 4): string =
  ## Render the symbol as text: '██' per dark module and two spaces per
  ## light module, one text line per module row, with `quiet` modules of
  ## light border (4 by default, like the crate's renderer).
  let w = q.moduleCount
  var blank = ""
  for i in 0 ..< w + 2 * quiet:
    blank.add "  "
  var rows = newSeq[string]()
  for i in 0 ..< quiet:
    rows.add blank
  for y in 0 ..< w:
    var line = ""
    for i in 0 ..< quiet:
      line.add "  "
    for x in 0 ..< w:
      if q.content[y * w + x]:
        line.add "██"
      else:
        line.add "  "
    for i in 0 ..< quiet:
      line.add "  "
    rows.add line
  for i in 0 ..< quiet:
    rows.add blank
  result = ""
  for i in 0 ..< rows.len:
    if i > 0:
      result.add "\n"
    result.add rows[i]
