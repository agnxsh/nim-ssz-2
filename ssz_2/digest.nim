{.push raises: [].}

import nimcrypto/[hash, sha2], stew/endians2

export hash

## SHA-256 over 64-byte inputs, the only shape a Merkle tree hashes.
##
## Two backends:
## * hashtree hashes many adjacent 64-byte inputs per call with SIMD kernels
##   selected at run time, on the platforms its assembly supports
## * nimcrypto serves compile-time evaluation and every other platform

const
  bytesPerChunk* = 32
  SSZ2_PREFER_HASHTREE* {.booldefine.} = true

type Digest* = MDigest[bytesPerChunk * 8]

when SSZ2_PREFER_HASHTREE and (defined(arm64) or defined(amd64)) and (
    (defined(linux) and (defined(gcc) or defined(clang))) or
    (defined(windows) and defined(gcc)) or
    (defined(macosx) and defined(clang) and defined(arm64))):
  import hashtree_abi
  const useHashtree* = true
else:
  const useHashtree* = false

func hashPairNimcrypto(a, b: Digest): Digest =
  var h: sha256
  h.init()
  h.update(a.data)
  h.update(b.data)
  h.finish()

func hashPair*(a, b: Digest): Digest =
  ## SHA-256 of `a || b`.
  when nimvm:
    hashPairNimcrypto(a, b)
  else:
    when useHashtree:
      var
        input {.noinit.}: array[2, Digest]
        res {.noinit.}: Digest
      input[0] = a
      input[1] = b
      hashtree_hash(addr res, addr input[0], 1)
      res
    else:
      hashPairNimcrypto(a, b)

func hashPairs*(output: var openArray[Digest], pairs: openArray[Digest]) =
  ## `output[i] = SHA-256(pairs[2 * i] || pairs[2 * i + 1])` for every `i`.
  ## `output` and `pairs` occupy disjoint memory.
  doAssert pairs.len == 2 * output.len, "one input pair per output digest"
  if output.len == 0:
    return
  when useHashtree:
    hashtree_hash(addr output[0], unsafeAddr pairs[0], uint64(output.len))
  else:
    for i in 0 ..< output.len:
      output[i] = hashPairNimcrypto(pairs[2 * i], pairs[2 * i + 1])

func hashPairsWithin*(nodes: var openArray[Digest], dst, src, count: int) =
  ## `nodes[dst + i] = SHA-256(nodes[src + 2 * i] || nodes[src + 2 * i + 1])`
  ## for `i < count`. The `count` outputs and `2 * count` inputs occupy
  ## disjoint ranges of `nodes`.
  if count == 0:
    return
  doAssert dst >= 0 and src >= 0 and
    dst + count <= nodes.len and src + 2 * count <= nodes.len,
    "hash ranges lie inside the node array"
  doAssert dst + count <= src or src + 2 * count <= dst,
    "hash input and output ranges are disjoint"
  when useHashtree:
    hashtree_hash(addr nodes[dst], addr nodes[src], uint64(count))
  else:
    for i in 0 ..< count:
      nodes[dst + i] =
        hashPairNimcrypto(nodes[src + 2 * i], nodes[src + 2 * i + 1])

func lengthChunk*(length: uint64): Digest =
  ## `length` as a little-endian `uint256` chunk.
  var res: Digest
  res.data[0 ..< 8] = length.toBytesLE()
  res

func mixInLength*(root: Digest, length: int): Digest =
  ## Root of an SSZ list: its contents root hashed with its length.
  hashPair(root, lengthChunk(uint64(length)))

const zeroHashesLen* = 48
  ## Tree depths covered by `zeroHashes`. The deepest SSZ tree of a beacon
  ## state, the validator registry, has depth 40.

func computeZeroHashes(): array[zeroHashesLen, Digest] =
  var res: array[zeroHashesLen, Digest]
  for i in 1 ..< zeroHashesLen:
    res[i] = hashPair(res[i - 1], res[i - 1])
  res

const zeroHashes* = computeZeroHashes()
  ## `zeroHashes[d]` is the root of an all-zero subtree with `2^d` leaves.

iterator byteChunks*(bytes: openArray[byte]): Digest =
  ## SSZ bytes as 32-byte leaf chunks, the final chunk zero-padded.
  var offset = 0
  while offset < bytes.len:
    let n = min(bytesPerChunk, bytes.len - offset)
    var chunk: Digest
    copyMem(addr chunk.data[0], unsafeAddr bytes[offset], n)
    yield chunk
    offset += n
