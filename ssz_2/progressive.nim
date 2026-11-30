{.push raises: [].}

import stew/bitops2, ./digest

export digest

## Geometry of the EIP-7916 progressive Merkle tree.
##
## Segment `k` is a binary subtree of `4^k` chunks at depth `2k`. The root is
## `hash(segment 0, hash(segment 1, ... hash(segment K, Bytes32(0))))`.
##
## Chunk generalized indices are stable in list length: chunk `c` in segment
## `k` at local offset `i = c - start(k)` has generalized index
## `((0b10 shl k or ((1 shl k) - 1)) shl 2k) + i` from the progressive root.

const progressiveSegments* = 22
  ## 22 segments cover `(4^22 - 1) / 3 > 2^42` chunks.

func computeSegmentStarts(): array[progressiveSegments, int] =
  var res: array[progressiveSegments, int]
  for k in 1 ..< progressiveSegments:
    res[k] = res[k - 1] * 4 + 1
  res

const progressiveSegmentStart* = computeSegmentStarts()
  ## First chunk of segment `k`: `(4^k - 1) / 3`.

func progressiveSegmentOfChunk*(chunk: int): int =
  ## Segment holding `chunk`: `floor(log4(3 * chunk + 1))`.
  log2trunc(3'u64 * uint64(chunk) + 1) shr 1

func progressiveSegmentsFor*(chunks: int): int =
  ## Number of segments a tree of `chunks` chunks occupies.
  if chunks == 0: 0 else: progressiveSegmentOfChunk(chunks - 1) + 1

template foldProgressiveSpine*(segments: int, k, segmentRoot: untyped): Digest =
  ## The right-to-left spine fold
  ## `hash(seg_0, hash(seg_1, ... hash(seg_last, Bytes32(0))))`, with
  ## `segmentRoot` evaluated once per segment index `k`.
  block:
    var acc = zeroHashes[0]
    for k in countdown(segments - 1, 0):
      acc = hashPair(segmentRoot, acc)
    acc
