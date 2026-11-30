{.push raises: [].}

import stew/bitops2

const wordBits = 64

type
  NodeRange* = object
    ## Half-open range `[start, stop)` of node or chunk indices.
    start*, stop*: uint32

  ChunkBits* = object
    ## A set of leaf chunks in two levels. Draining and clearing visit only
    ## the touched words, and `anyIn` over a wide range tests whole summary
    ## words.
    words: seq[uint64]
    summary: seq[uint64] ## Bit `i` is set iff `words[i] != 0`.

func anyIn(words: openArray[uint64], start, stop: int): bool =
  if start >= stop:
    return false
  let
    first = start div wordBits
    last = (stop - 1) div wordBits
    head = not 0'u64 shl (start mod wordBits)
    tail = not 0'u64 shr (wordBits - 1 - (stop - 1) mod wordBits)
  if first == last:
    return (words[first] and head and tail) != 0
  if (words[first] and head) != 0 or (words[last] and tail) != 0:
    return true
  for w in first + 1 ..< last:
    if words[w] != 0:
      return true
  false

func markWord(bits: var ChunkBits, w: int, mask: uint64) =
  bits.words[w] = bits.words[w] or mask
  bits.summary[w div wordBits] =
    bits.summary[w div wordBits] or (1'u64 shl (w mod wordBits))

func mark*(bits: var ChunkBits, chunk: int) =
  bits.markWord(chunk div wordBits, 1'u64 shl (chunk mod wordBits))

func markAll*(bits: var ChunkBits) =
  for word in bits.words.mitems:
    word = not 0'u64
  for word in bits.summary.mitems:
    word = not 0'u64
  if bits.summary.len > 0:
    let unused = bits.summary.len * wordBits - bits.words.len
    bits.summary[^1] = not 0'u64 shr unused

func isEmpty*(bits: ChunkBits): bool =
  for word in bits.summary:
    if word != 0:
      return false
  true

func anyIn*(bits: ChunkBits, start, stop: int): bool =
  ## Whether any chunk in `[start, stop)` is marked.
  let
    wholeStart = (start + wordBits - 1) div wordBits
    wholeStop = stop div wordBits
  if wholeStart >= wholeStop:
    return bits.words.anyIn(start, stop)
  bits.words.anyIn(start, wholeStart * wordBits) or
    bits.summary.anyIn(wholeStart, wholeStop) or
    bits.words.anyIn(wholeStop * wordBits, stop)

func capacity*(bits: ChunkBits): int =
  bits.words.len * wordBits

func resize*(bits: var ChunkBits, chunks: int) =
  ## Size the set for `chunks` chunks. Shrinking requires an empty set.
  let words = (chunks + wordBits - 1) div wordBits
  doAssert words >= bits.words.len or bits.isEmpty, "shrinking a marked bitmap"
  bits.words.setLen(words)
  bits.summary.setLen((words + wordBits - 1) div wordBits)

template takeWords(bits: var ChunkBits, w, word, body: untyped) =
  ## Run `body` for every marked word in ascending order, with its index `w`
  ## and its content `word`, and leave the set empty.
  for s in 0 ..< bits.summary.len:
    var touched = bits.summary[s]
    bits.summary[s] = 0
    while touched != 0:
      let w {.inject.} = s * wordBits + trailingZeros(touched)
      touched = touched and (touched - 1)
      var word {.inject.} = bits.words[w]
      bits.words[w] = 0
      body

func clear*(bits: var ChunkBits) =
  bits.takeWords(w, word):
    discard

func drainInto*(
    bits: var ChunkBits, done: var ChunkBits, ranges: var seq[NodeRange]) =
  ## Move the marks into `done`, and store them in `ranges` as sorted,
  ## disjoint, maximal ranges.
  ranges.setLen(0)
  bits.takeWords(w, word):
    done.markWord(w, word)
    let base = uint32(w * wordBits)
    while word != 0:
      # Each pass takes the lowest range of ones:
      #   word          0b0111_0110
      #   lowest        0b0000_0010
      #   word + lowest 0b0111_1000  the carry clears the range
      #   rest          0b0111_0000  `and word` drops the carried-in bit
      #   range         0b0000_0110  chunks [1, 3), then [4, 7)
      let
        lowest = word and (0'u64 - word)
        rest = word and (word + lowest)
        range = word xor rest
        start = base + uint32(trailingZeros(range))
        stop = base + uint32(wordBits - leadingZeros(range))
      if ranges.len > 0 and ranges[^1].stop == start:
        ranges[^1].stop = stop
      else:
        ranges.add NodeRange(start: start, stop: stop)
      word = rest
