{.push raises: [].}
{.used.}

import unittest2, ../ssz_2/chunk_bits

func marked(chunks: int, marks: openArray[int]): ChunkBits =
  var bits: ChunkBits
  bits.resize(chunks)
  for c in marks:
    bits.mark(c)
  bits

func drain(bits: var ChunkBits): seq[NodeRange] =
  var
    done: ChunkBits
    ranges: seq[NodeRange]
  done.resize(bits.capacity)
  bits.drainInto(done, ranges)
  ranges

func r(start, stop: int): NodeRange =
  NodeRange(start: uint32(start), stop: uint32(stop))

suite "chunk bits":
  test "drain emits sorted maximal ranges":
    var bits = marked(256, [9, 3, 4, 5, 3, 100, 0])
    check drain(bits) == @[r(0, 1), r(3, 6), r(9, 10), r(100, 101)]

  test "drain merges ranges across word boundaries":
    var marks: seq[int]
    for c in 60 ..< 200: marks.add c
    for c in 4094 ..< 4098: marks.add c
    var bits = marked(8192, marks)
    check drain(bits) == @[r(60, 200), r(4094, 4098)]

  test "drain handles full words and the final bit":
    let chunks = 64 * 64 * 2
    var marks: seq[int]
    for c in 0 ..< 64: marks.add c
    marks.add chunks - 1
    var bits = marked(chunks, marks)
    check drain(bits) == @[r(0, 64), r(chunks - 1, chunks)]

  test "drain clears and marks again":
    var bits = marked(4096, [7, 8, 1000])
    check not bits.isEmpty
    discard drain(bits)
    check:
      bits.isEmpty
      drain(bits).len == 0
    bits.mark(8)
    bits.mark(2000)
    check drain(bits) == @[r(8, 9), r(2000, 2001)]

  test "drain matches a naive scan":
    let chunks = 3 * 4096 + 17
    var
      marks: seq[int]
      expected: seq[NodeRange]
    for c in 0 ..< chunks:
      if (c * 2654435761) mod 7 < 3:
        marks.add c
        if expected.len > 0 and int(expected[^1].stop) == c:
          inc expected[^1].stop
        else:
          expected.add r(c, c + 1)
    var bits = marked(chunks, marks)
    check drain(bits) == expected

  test "clear forgets marks and resize grows":
    var bits = marked(128, [5, 127])
    bits.clear()
    bits.resize(8192)
    check bits.isEmpty
    bits.mark(8191)
    check drain(bits) == @[r(8191, 8192)]

  test "drain moves the marks into done":
    var
      bits = marked(8192, [3, 4000])
      done = marked(8192, [5])
      ranges: seq[NodeRange]
    bits.drainInto(done, ranges)
    check:
      bits.isEmpty
      drain(done) == @[r(3, 4), r(5, 6), r(4000, 4001)]

  test "anyIn matches a naive scan":
    let
      chunks = 3 * 4096 + 17
      marks = [0, 63, 64, 700, 4095, 4096, 9000, chunks - 1]
      bits = marked(chunks, marks)
    var start = 0
    while start < chunks:
      for len in [1, 2, 63, 64, 65, 128, 4096, 4097, 8192, chunks]:
        let stop = min(start + len, chunks)
        var want = false
        for m in marks:
          if m >= start and m < stop:
            want = true
        check bits.anyIn(start, stop) == want
      start += 61

  test "markAll then clear":
    var bits = marked(5000, [])
    bits.markAll()
    check:
      bits.anyIn(4999, 5000)
      bits.anyIn(0, 5000)
    bits.clear()
    check:
      bits.isEmpty
      not bits.anyIn(0, 5000)
