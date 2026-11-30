{.push raises: [].}
{.used.}

import unittest2, nimcrypto/sha2, ../ssz_2/digest

func reference(a, b: Digest): Digest =
  var h: sha256
  h.init()
  h.update(a.data)
  h.update(b.data)
  h.finish()

func filled(v: int): Digest =
  var res: Digest
  for b in res.data.mitems:
    b = byte(v)
  res

suite "digest":
  test "hashPair matches nimcrypto":
    check hashPair(filled(1), filled(2)) == reference(filled(1), filled(2))

  test "hashPairs matches hashPair for every batch size":
    var pairs: seq[Digest]
    for i in 0 ..< 2 * 49:
      pairs.add filled(i)
    for n in 0 .. 49:
      var output = newSeq[Digest](n)
      hashPairs(output, pairs.toOpenArray(0, 2 * n - 1))
      for i in 0 ..< n:
        check output[i] == reference(pairs[2 * i], pairs[2 * i + 1])

  test "hashPairsWithin hashes disjoint ranges of one array":
    var nodes: seq[Digest]
    for i in 0 ..< 64:
      nodes.add filled(i)
    let expected = reference(nodes[40], nodes[41])
    hashPairsWithin(nodes, 3, 40, 5)
    check:
      nodes[3] == expected
      nodes[7] == reference(nodes[48], nodes[49])

  test "zero hashes chain":
    check zeroHashes[0] == default(Digest)
    for i in 1 ..< zeroHashesLen:
      check zeroHashes[i] == reference(zeroHashes[i - 1], zeroHashes[i - 1])

  test "byteChunks pads the tail":
    var bytes: seq[byte]
    for i in 0 ..< 40:
      bytes.add byte(i + 1)
    var chunks: seq[Digest]
    for chunk in byteChunks(bytes):
      chunks.add chunk
    check:
      chunks.len == 2
      chunks[0].data[31] == 32
      chunks[1].data[7] == 40
      chunks[1].data[8] == 0
