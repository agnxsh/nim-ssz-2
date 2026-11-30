{.push raises: [].}
{.used.}

import std/sets, unittest2, ../ssz_2/page_format

let
  p4 = TreeSpec.init(uint64, 4)
  p32 = TreeSpec.init(uint64, 32)

proc flatNodes(format: TreeFormat, spec: TreeSpec): seq[int] =
  var res: seq[int]
  case format.kind
  of HashFormat.Fixed:
    for n in 1 ..< 2 * format.chunkCapacity:
      res.add n
  of HashFormat.Progressive:
    for k in 0 .. format.lastSegment:
      for i in 1 ..< 1 shl (2 * k):
        res.add spec.segmentOffset[k] + i
      let leaf0 = format.dataStart(spec) + progressiveSegmentStart[k]
      for n in leaf0 ..< leaf0 + (1 shl (2 * k)):
        res.add n
  res

proc checkPartition(format: TreeFormat, spec: TreeSpec) =
  ## Pages partition the flat tree nodes, descending from the root by
  ## `pathTo` lands on the page row and slot holding each node, and every
  ## page on the path of a leaf spans the chunk of that leaf.
  var seen: HashSet[int]
  for s in 0 ..< format.subtreeCount:
    let sub = Subtree.init(format, spec, s)
    for pageLevel in 0 ..< sub.pageLevels(spec):
      for index in 0 ..< 1 shl sub.topLevel(spec, pageLevel):
        let at = PagePos(pageLevel: pageLevel, index: index)
        for row in sub.rowsOf(spec, at):
          check 2 * row.len <= spec.pageNodes
          for n in row.node ..< row.node + row.len:
            check not seen.containsOrIncl(n)
  let expected = flatNodes(format, spec)
  check seen == expected.toHashSet()

  for n in expected:
    let
      location = format.locate(spec, n).expect("node inside the tree")
      sub = Subtree.init(format, spec, location.subtree)
      chunk = sub.leavesOffset + location.pos
      isLeaf = location.level == sub.height
    var at = sub.root(spec)
    for j in sub.pathTo(spec, location.level, location.pos):
      check j < sub.childCount(spec, at)
      if isLeaf:
        let span = sub.chunksUnder(spec, at)
        check chunk >= span.start and chunk < span.stop
      at = sub.child(spec, at, j)
    var found = false
    for row in sub.rowsOf(spec, at):
      if n >= row.node and n < row.node + row.len:
        found = true
        check sub.pageSlot(spec, location.level, location.pos) ==
          row.len + n - row.node
    check found
    if isLeaf:
      let span = sub.chunksUnder(spec, at)
      check chunk >= span.start and chunk < span.stop

proc checkLocateIsTotal(format: TreeFormat, spec: TreeSpec) =
  let nodes = flatNodes(format, spec).toHashSet()
  var stop = 0
  for n in nodes:
    stop = max(stop, n)
  for n in 0 ..< stop + 2 * spec.pageNodes:
    check format.locate(spec, n).isSome == (n in nodes)

suite "page format":
  test "fixed pages partition the heap":
    for h in 0 ..< 9:
      checkPartition(TreeFormat.fixed(1 shl h), p4)
      checkPartition(TreeFormat.fixed(1 shl h), p32)

  test "progressive pages partition every segment":
    for lastSegment in 0 ..< 5:
      checkPartition(TreeFormat.progressive(lastSegment), p4)
      checkPartition(TreeFormat.progressive(lastSegment), p32)

  test "locate refuses padding and indices past the tree":
    for h in 0 ..< 8:
      checkLocateIsTotal(TreeFormat.fixed(1 shl h), p4)
      checkLocateIsTotal(TreeFormat.fixed(1 shl h), p32)
    for lastSegment in 0 ..< 5:
      checkLocateIsTotal(TreeFormat.progressive(lastSegment), p4)
      checkLocateIsTotal(TreeFormat.progressive(lastSegment), p32)

  test "segment offsets are page aligned and contiguous":
    for pageNodes in [8, 16, 32, 64, 128, 256, 512, 1024]:
      let spec = TreeSpec.init(uint64, pageNodes)
      for k in 0 ..< maxSegments:
        check:
          spec.segmentOffset[k] mod pageNodes == 0
          spec.segmentOffset[k + 1] - spec.segmentOffset[k] ==
            max(1 shl (2 * k), pageNodes)

  test "progressive capacity rounds to a segment boundary":
    check:
      progressiveLastSegmentFor(1) == 0
      progressiveLastSegmentFor(2) == 1
      progressiveLastSegmentFor(5) == 1
      progressiveLastSegmentFor(6) == 2
      TreeFormat.progressive(2).dataCapacity == 21
