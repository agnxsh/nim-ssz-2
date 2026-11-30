{.push raises: [].}
{.used.}

import
  unittest2,
  ../ssz_2/merkleize

import ssz_serialization except Digest, bytesPerChunk
import ssz_serialization/merkleization except
  Digest, bytesPerChunk, zeroHashes, mixInLength

type
  Checkpoint = object
    epoch: uint64
    root: Digest

  Gapped {.sszActiveFields: [1, 0, 1].} = object
    a: uint64
    b: uint64

func chunk(v: int): Digest =
  var res: Digest
  for i in 0 ..< 28:
    res.data[i] = 0xff
  res.data[28] = byte(v)
  res.data[29] = byte(v shr 8)
  res

func chunks(n: int): seq[Digest] =
  var res: seq[Digest]
  for i in 0 ..< n:
    res.add chunk(i)
  res

func progressiveReference(chunks: openArray[Digest], leaves: int): Digest =
  ## Transcription of the EIP-7916 `merkleize_progressive` pseudocode.
  if chunks.len == 0:
    return default(Digest)
  let split = min(chunks.len, leaves)
  var stack = MerkleStack.init(leaves)
  for i in 0 ..< split:
    stack.push(chunks[i])
  hashPair(
    stack.finalize(),
    progressiveReference(chunks.toOpenArray(split, chunks.high), 4 * leaves))

suite "merkleize":
  test "MerkleStack list roots match hash_tree_root":
    for n in [0, 1, 2, 3, 31, 32, 33, 100, 1024]:
      let leaves = chunks(n)
      var stack = MerkleStack.init(1024)
      check hashList(stack, leaves) ==
        hash_tree_root(List[Digest, 1024].init(leaves))

  test "merkleize pads to a power of two":
    for n in [1, 2, 3, 5, 8, 17, 32, 33, 64, 100]:
      let leaves = chunks(n)
      var stack = MerkleStack.init(n)
      check merkleize(leaves) == hashVector(stack, leaves)

  test "merkleize of container fields matches hash_tree_root":
    let checkpoint = Checkpoint(epoch: 77, root: chunk(5))
    check merkleize([uint64Chunk(77), chunk(5)]) == hash_tree_root(checkpoint)

  test "empty roots":
    check:
      MerkleStack.emptyListRoot(1024) ==
        hash_tree_root(List[Digest, 1024].init(@[]))
      MerkleStack.emptyRoot(8) == zeroHashes[3]

  test "progressive hashing matches the reference recursion":
    let leaves = chunks(200)
    for n in 0 .. 200:
      let expected = progressiveReference(leaves.toOpenArray(0, n - 1), 1)
      var hasher = ProgressiveHasher.init()
      for i in 0 ..< n:
        hasher.push(leaves[i])
      check:
        merkleizeProgressive(leaves.toOpenArray(0, n - 1)) == expected
        hasher.finalize() == expected

  test "a merkleizer keeps absorbing after finalize":
    let leaves = chunks(30)
    var hasher = ProgressiveHasher.init()
    for i in 0 ..< 30:
      hasher.push(leaves[i])
      check hasher.finalize() ==
        merkleizeProgressive(leaves.toOpenArray(0, i))

  test "basic lists match hash_tree_root":
    var vals: seq[uint64]
    for i in 1 .. 101:
      vals.add uint64(i)
      var
        stack = MerkleStack.init(256)
        hasher = ProgressiveHasher.init()
      check:
        hashBasicList(stack, vals) ==
          hash_tree_root(List[uint64, 1024].init(vals))
        hashBasicList(hasher, vals) == hash_tree_root(vals)

  test "byte lists and fixed bytes match hash_tree_root":
    var bytes: seq[byte]
    for i in 0 ..< 100:
      bytes.add byte(i)
      var stack = MerkleStack.init(8)
      check hashByteList(stack, bytes) ==
        hash_tree_root(List[byte, 256].init(bytes))
    var signature: array[96, byte]
    for i, b in signature.mpairs:
      b = byte(i * 3)
    check hashFixedBytes(signature) == hash_tree_root(signature)

  test "bitlists match hash_tree_root":
    for bits in [0, 1, 7, 8, 9, 255, 256, 257, 300, 1000]:
      var list = BitList[2048].init(bits)
      for i in countup(0, bits - 1, 3):
        list.setBit(i)
      let data = list.bytes
      var stack = MerkleStack.init(2048 div 256)
      check:
        bitlistLen(data) == bits
        hashBitlist(stack, data, bits) == hash_tree_root(list)

  test "merkleizeEach roots consecutive trees":
    let
      leaves = chunks(64)
      eachRoot = merkleizeEach(leaves, 8)
    check eachRoot.len == 8
    for i in 0 ..< 8:
      check eachRoot[i] == merkleize(leaves.toOpenArray(8 * i, 8 * i + 7))

  test "progressive containers match hash_tree_root":
    var active: Digest
    active.data[0] = 0b101
    check:
      progressiveContainerRoot(
        [uint64Chunk(7), default(Digest), uint64Chunk(9)], active) ==
        hash_tree_root(Gapped(a: 7, b: 9))
      packedActiveFields(13).data[0] == 0xff
      packedActiveFields(13).data[1] == 0x1f

  test "merkle branches verify":
    let
      leaves = chunks(8)
      level1 = merkleizeEach(leaves, 2)
      level2 = merkleizeEach(level1, 2)
      root = merkleize(leaves)
      branch = [leaves[4], level1[3], level2[0]]
    check:
      isValidMerkleBranch(leaves[5], branch, 3, 5, root)
      not isValidMerkleBranch(leaves[5], branch, 3, 4, root)
      not isValidMerkleBranch(leaves[5], branch.toOpenArray(0, 1), 3, 5, root)
