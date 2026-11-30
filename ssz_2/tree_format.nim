{.push raises: [].}

import std/math, results, stew/bitops2, ./[progressive, scalar]

export results, progressive, scalar

const
  maxSegments* = 16
    ## Progressive segments a flat tree holds: `(4^16 - 1) / 3` chunks.
  validatorRegistryLimit* = 1 shl 40

type
  HashFormat* {.pure.} = enum
    Fixed       ## Binary tree padded to the SSZ limit: `List` and `Vector`.
    Progressive ## EIP-7916 progressive tree: `ProgressiveList`.

  TreeSpec* = object
    ## One SSZ list or vector of basic values: its element packing, page size
    ## and limit.
    valsPerChunk*: int
    pageNodes*: int
      ## Nodes per copy-on-write page. Lists written at scattered indices
      ## favour small pages, so each write copies few nodes. Lists rewritten
      ## in bulk favour large pages, so a commit handles few pages.
    levelsPerPage*: int
    sszLimit*: int
      ## `N` of `Vector[T, N]` or `List[T, N]`. The root is padded to this
      ## depth, however few leaves the tree holds.
    isList*: bool
      ## A list mixes its length into the root and can grow; a vector does
      ## neither.
    segmentOffset*: array[maxSegments + 1, int]
      ## Where the internal nodes of each progressive segment start in the
      ## flat tree, aligned to `pageNodes`.

  TreeFormat* = object
    ## Layout of a flat tree: its hash format and its capacity.
    kind*: HashFormat
    size: int ## Fixed: chunk capacity. Progressive: index of the last segment.

  NodeLocation* = object
    ## A flat-tree node as a position inside one binary subtree.
    subtree*: int
    level*: int
    pos*: int

func divCeil*(a, b: int): int =
  (a + b - 1) div b

func segmentOffsets(pageNodes: int): array[maxSegments + 1, int] =
  var res: array[maxSegments + 1, int]
  for k in 1 .. maxSegments:
    res[k] = res[k - 1] + max(1 shl (2 * (k - 1)), pageNodes)
  res

func init*(
    _: type TreeSpec, T: type SszScalar, pageNodes: int,
    sszLimit = validatorRegistryLimit, isList = true): TreeSpec =
  doAssert pageNodes >= 2 and isPowerOfTwo(pageNodes),
    "page size is a power of two of at least 2 nodes"
  doAssert pageNodes <= 4096,
    "node indices of a 16-segment tree fit 32 bits up to 4096 nodes per page"
  doAssert sszLimit > 0, "SSZ limit is positive"
  TreeSpec(
    valsPerChunk: valsPerChunk(T),
    pageNodes: pageNodes,
    levelsPerPage: log2trunc(uint64(pageNodes)),
    sszLimit: sszLimit,
    isList: isList,
    segmentOffset: segmentOffsets(pageNodes))

func fixed*(_: type TreeFormat, chunkCapacity: int): TreeFormat =
  TreeFormat(kind: HashFormat.Fixed, size: chunkCapacity)

func progressive*(_: type TreeFormat, lastSegment: int): TreeFormat =
  doAssert lastSegment < maxSegments, "segment index fits the flat tree"
  TreeFormat(kind: HashFormat.Progressive, size: lastSegment)

func chunkCapacity*(format: TreeFormat): int =
  ## Leaf chunks of a fixed tree: a power of two, or zero for an empty tree.
  doAssert format.kind == HashFormat.Fixed
  format.size

func lastSegment*(format: TreeFormat): int =
  doAssert format.kind == HashFormat.Progressive
  format.size

func progressiveLastSegmentFor*(chunks: int): int =
  ## Last segment of the smallest progressive tree holding `chunks` chunks.
  progressiveSegmentOfChunk(max(chunks, 1) - 1)

func dataCapacity*(format: TreeFormat): int =
  ## Leaf chunks the layout holds.
  case format.kind
  of HashFormat.Fixed: format.size
  of HashFormat.Progressive: progressiveSegmentStart[format.size + 1]

func dataStart*(format: TreeFormat, spec: TreeSpec): int =
  ## Index of the first leaf chunk in the node array.
  case format.kind
  of HashFormat.Fixed: format.size
  of HashFormat.Progressive: spec.segmentOffset[format.size + 1]

func numNodes*(format: TreeFormat, spec: TreeSpec): int =
  ## Length of the node array.
  case format.kind
  of HashFormat.Fixed: 2 * format.size
  of HashFormat.Progressive: format.dataStart(spec) + format.dataCapacity

func leafPos*(format: TreeFormat, spec: TreeSpec, chunk: int): int =
  format.dataStart(spec) + chunk

func subtreeCount*(format: TreeFormat): int =
  ## Binary subtrees of the layout: one for a fixed tree, one per segment for
  ## a progressive tree.
  case format.kind
  of HashFormat.Fixed: 1
  of HashFormat.Progressive: format.size + 1

func locate*(format: TreeFormat, spec: TreeSpec, n: int): Opt[NodeLocation] =
  ## Flat-tree node `n` as a subtree position, or `none` for padding slots and
  ## indices outside the tree.
  let dataStart = format.dataStart(spec)
  case format.kind
  of HashFormat.Fixed:
    if n < 1 or n >= 2 * format.size:
      return Opt.none(NodeLocation)
    let level = log2trunc(uint64(n))
    Opt.some(NodeLocation(subtree: 0, level: level, pos: n - (1 shl level)))
  of HashFormat.Progressive:
    if n >= dataStart:
      let chunk = n - dataStart
      if chunk >= format.dataCapacity:
        return Opt.none(NodeLocation)
      let s = progressiveSegmentOfChunk(chunk)
      return Opt.some(NodeLocation(
        subtree: s, level: 2 * s, pos: chunk - progressiveSegmentStart[s]))
    for k in countdown(format.size, 1):
      if spec.segmentOffset[k] <= n:
        let local = n - spec.segmentOffset[k]
        if local < 1 or local >= 1 shl (2 * k):
          return Opt.none(NodeLocation)
        let level = log2trunc(uint64(local))
        return Opt.some(NodeLocation(
          subtree: k, level: level, pos: local - (1 shl level)))
    Opt.none(NodeLocation)
