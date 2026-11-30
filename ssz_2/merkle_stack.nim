{.push raises: [].}

import stew/bitops2, ./[digest, progressive]

export digest, progressive

## Streaming Merkle root builders. A merkleizer absorbs 32-byte chunks with
## `push` and yields the root with `finalize`, which leaves the merkleizer
## usable for further pushes:
## * `MerkleStack` pads to a fixed leaf capacity: `List[T, N]`, `Vector[T, N]`
## * `ProgressiveHasher` is unbounded: EIP-7916 `ProgressiveList[T]`

type
  ParkedRoot = object
    height: uint8
    root: Digest

  MerkleStack* = object
    ## Stack of parked subtree roots, with heights strictly decreasing from
    ## bottom to top. `finalize` pads the tree to the leaf capacity. A
    ## default-initialized stack has capacity 1.
    parked: array[zeroHashesLen, ParkedRoot]
    len: int
    targetDepth: int

  ProgressiveHasher* = object
    stack: MerkleStack
    segmentRoots: array[progressiveSegments, Digest]
    segments: int
    filled: int

func depthFor(capacity: int): int =
  log2trunc(nextPow2(uint64(max(capacity, 1))))

func init*(_: type MerkleStack, capacity: int): MerkleStack =
  ## A builder for a tree of `capacity` leaves, rounded up to a power of two.
  MerkleStack(targetDepth: depthFor(capacity))

func emptyRoot*(_: type MerkleStack, capacity: int): Digest =
  ## Root of an all-zero tree of `capacity` leaves.
  zeroHashes[depthFor(capacity)]

func emptyListRoot*(_: type MerkleStack, capacity: int): Digest =
  ## `hash_tree_root` of an empty `List[_, capacity]`.
  mixInLength(MerkleStack.emptyRoot(capacity), 0)

func push*(stack: var MerkleStack, leaf: Digest) =
  ## Absorb a leaf, combining upward with every left sibling parked at the
  ## same height.
  var
    current = leaf
    height = 0'u8
  while stack.len > 0 and stack.parked[stack.len - 1].height == height:
    current = hashPair(stack.parked[stack.len - 1].root, current)
    dec stack.len
    inc height
  stack.parked[stack.len] = ParkedRoot(height: height, root: current)
  inc stack.len

func finalize*(stack: MerkleStack): Digest =
  ## Root of the tree padded to the leaf capacity with zero subtrees.
  if stack.len == 0:
    return zeroHashes[stack.targetDepth]
  var
    top = stack.len - 1
    current = stack.parked[top].root
    height = int(stack.parked[top].height)
  while height < stack.targetDepth:
    if top > 0 and int(stack.parked[top - 1].height) == height:
      dec top
      current = hashPair(stack.parked[top].root, current)
    else:
      current = hashPair(current, zeroHashes[height])
    inc height
  current

func listRoot*(stack: MerkleStack, len: int): Digest =
  mixInLength(stack.finalize(), len)

func init*(_: type ProgressiveHasher): ProgressiveHasher =
  ProgressiveHasher()

func push*(hasher: var ProgressiveHasher, chunk: Digest) =
  hasher.stack.push(chunk)
  inc hasher.filled
  let k = hasher.segments
  if hasher.filled == 1 shl (2 * k):
    # Segment `k` holds `4^k` chunks; segment `k + 1` holds `4^(k + 1)`.
    hasher.segmentRoots[k] = hasher.stack.finalize()
    inc hasher.segments
    hasher.stack = MerkleStack.init(1 shl (2 * (k + 1)))
    hasher.filled = 0

func finalize*(hasher: ProgressiveHasher): Digest =
  ## Progressive root, without length mix-in.
  let partial = hasher.stack.finalize()
  foldProgressiveSpine(
    hasher.segments + (if hasher.filled > 0: 1 else: 0), k):
      if k < hasher.segments: hasher.segmentRoots[k] else: partial
