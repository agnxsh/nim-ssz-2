{.push raises: [].}

import stew/bitops2, ./[merkle_stack, scalar]

export merkle_stack, scalar

## Chunks to root for values hashed in one pass: byte packing, the
## `merkleize` family, list and vector hashers, progressive containers and
## Merkle branch verification.

const merkleInlineChunks = 32
  ## Widest tree hashed on the stack with one batched call per level.

func uint64Chunk*(v: uint64): Digest =
  lengthChunk(v)

template packByteChunks*(data: openArray[byte], chunk, body: untyped) =
  ## Run `body` for each 32-byte `chunk` of `data`, the tail zero-padded.
  for chunk in byteChunks(data):
    body

func merkleizeInline(chunks: openArray[Digest], leafCount: int): Digest =
  ## Each level is hashed with one batched call, alternating between two
  ## buffers so the input and output of a call are disjoint.
  var
    a: array[merkleInlineChunks, Digest]
    b: array[merkleInlineChunks div 2, Digest]
    width = leafCount
    inA = true
  for i, chunk in chunks:
    a[i] = chunk
  while width > 1:
    let half = width div 2
    if inA:
      hashPairs(b.toOpenArray(0, half - 1), a.toOpenArray(0, width - 1))
    else:
      hashPairs(a.toOpenArray(0, half - 1), b.toOpenArray(0, width - 1))
    inA = not inA
    width = half
  if inA: a[0] else: b[0]

func merkleizeTo*(chunks: openArray[Digest], leafCount: int): Digest =
  ## Root of `chunks` in a tree of `leafCount` leaves, a power of two, with
  ## zero padding: a fixed list limit or a progressive segment width.
  doAssert leafCount > 0 and (leafCount and (leafCount - 1)) == 0,
    "leaf count is a power of two"
  doAssert chunks.len <= leafCount, "chunks fit the tree"
  if leafCount <= merkleInlineChunks:
    return merkleizeInline(chunks, leafCount)
  var stack = MerkleStack.init(leafCount)
  for chunk in chunks:
    stack.push(chunk)
  stack.finalize()

func merkleize*(chunks: openArray[Digest]): Digest =
  ## Root of `chunks`, padded to a power of two.
  merkleizeTo(chunks, int(nextPow2(uint64(max(chunks.len, 1)))))

func merkleizeBytes*(bytes: openArray[byte], chunkCapacity: int): Digest =
  ## Root of `bytes` packed into 32-byte chunks in a tree of `chunkCapacity`
  ## leaves, rounded up to a power of two. No length mix-in.
  var stack = MerkleStack.init(chunkCapacity)
  packByteChunks(bytes, chunk):
    stack.push(chunk)
  stack.finalize()

func hashFixedBytes*(data: openArray[byte]): Digest =
  ## `hash_tree_root` of a fixed-size byte vector such as a BLS signature.
  merkleizeBytes(data, (data.len + bytesPerChunk - 1) div bytesPerChunk)

func merkleizeEach*(chunks: seq[Digest], width: int): seq[Digest] =
  ## Roots of consecutive trees of `width` chunks each, with one batched call
  ## per level across all trees.
  doAssert width > 0 and (width and (width - 1)) == 0,
    "tree width is a power of two"
  doAssert chunks.len mod width == 0, "chunks fill whole trees"
  var
    level = chunks
    parents: seq[Digest]
  for _ in 0 ..< log2trunc(uint64(width)):
    parents.setLen(level.len div 2)
    hashPairs(parents, level)
    swap(level, parents)
  level

func merkleizeProgressive*(chunks: openArray[Digest]): Digest =
  ## EIP-7916 `merkleize_progressive`. Empty input yields the zero chunk.
  foldProgressiveSpine(progressiveSegmentsFor(chunks.len), k):
    block:
      let
        start = progressiveSegmentStart[k]
        leafCount = 1 shl (2 * k)
        stop = min(chunks.len, start + leafCount)
      merkleizeTo(chunks.toOpenArray(start, stop - 1), leafCount)

func hashList*[M](merkleizer: var M, leaves: openArray[Digest]): Digest =
  ## `hash_tree_root` of a list of per-element roots: `MerkleStack` for
  ## `List[T, N]`, `ProgressiveHasher` for `ProgressiveList[T]`.
  mixin push, finalize
  for leaf in leaves:
    merkleizer.push(leaf)
  mixInLength(merkleizer.finalize(), leaves.len)

func hashVector*[M](merkleizer: var M, leaves: openArray[Digest]): Digest =
  ## `hash_tree_root` of a vector of per-element roots.
  mixin push, finalize
  for leaf in leaves:
    merkleizer.push(leaf)
  merkleizer.finalize()

func hashBasicList*[M; T: SszScalar](
    merkleizer: var M, values: openArray[T]): Digest =
  ## `hash_tree_root` of a list of basic values: `MerkleStack` sized in
  ## chunks for `List[T, N]`, `ProgressiveHasher` for `ProgressiveList[T]`.
  mixin push, finalize
  const perChunk = valsPerChunk(T)
  var
    chunk: Digest
    lane = 0
  for v in values:
    chunk.setLane(lane, v)
    inc lane
    if lane == perChunk:
      merkleizer.push(chunk)
      chunk = default(Digest)
      lane = 0
  if lane > 0:
    merkleizer.push(chunk)
  mixInLength(merkleizer.finalize(), values.len)

func hashByteList*[M](merkleizer: var M, bytes: openArray[byte]): Digest =
  ## `hash_tree_root` of `ByteList[N]` or `ProgressiveByteList`.
  mixin push, finalize
  packByteChunks(bytes, chunk):
    merkleizer.push(chunk)
  mixInLength(merkleizer.finalize(), bytes.len)

func bitlistLen*(data: openArray[byte]): int =
  ## Number of bits of a serialized bitlist, located by its delimiter bit.
  if data.len == 0 or data[^1] == 0:
    return 0
  (data.len - 1) * 8 + log2trunc(data[^1])

func hashBitlist*[M](
    merkleizer: var M, data: openArray[byte], bitLen: int): Digest =
  ## `hash_tree_root` of a serialized bitlist of `bitLen` bits, with the
  ## delimiter bit cleared from the hashed content.
  mixin push, finalize
  let contentBytes = (bitLen + 7) div 8
  var offset = 0
  while offset < contentBytes:
    let n = min(bytesPerChunk, contentBytes - offset)
    var chunk: Digest
    copyMem(addr chunk.data[0], unsafeAddr data[offset], n)
    if offset + n == contentBytes and bitLen mod 8 != 0:
      chunk.data[n - 1] = chunk.data[n - 1] and not (1'u8 shl (bitLen mod 8))
    merkleizer.push(chunk)
    offset += n
  mixInLength(merkleizer.finalize(), bitLen)

func packedActiveFields*(n: int): Digest =
  ## `pack_bits([1] * n)` as a `Bitvector[256]` chunk: the `active_fields`
  ## mask of an EIP-7495 progressive container with `n` fields, all active.
  doAssert n <= 256
  var res: Digest
  for i in 0 ..< n:
    res.data[i div 8] = res.data[i div 8] or (1'u8 shl (i mod 8))
  res

func mixInActiveFields*(root, activeFields: Digest): Digest =
  hashPair(root, activeFields)

func progressiveContainerRoot*(
    fieldRoots: openArray[Digest], activeFields: Digest): Digest =
  ## `hash_tree_root` of an EIP-7495 progressive container from the roots of
  ## its fields. An inactive field occupies its slot as a zero chunk.
  doAssert fieldRoots.len <= 256
  mixInActiveFields(merkleizeProgressive(fieldRoots), activeFields)

func isValidMerkleBranch*(
    leaf: Digest, branch: openArray[Digest], depth: int, index: uint64,
    root: Digest): bool =
  ## Consensus spec `is_valid_merkle_branch`. `branch` holds the siblings
  ## from the leaf level upward. Bit `i` of `index` selects the side the
  ## running hash takes at level `i`.
  if branch.len < depth:
    return false
  var value = leaf
  for i in 0 ..< depth:
    value =
      if ((index shr i) and 1) == 0: hashPair(value, branch[i])
      else: hashPair(branch[i], value)
  value == root
