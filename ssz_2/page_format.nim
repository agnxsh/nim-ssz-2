{.push raises: [].}

import stew/bitops2, ./tree_format

export tree_format

type
  Subtree* = object
    ## One binary subtree of a flat tree, and how it is cut into pages.
    ##
    ## The flat tree is one array: internal nodes in heap order, then the
    ## leaves. A fixed tree is a single subtree; a progressive tree has one
    ## per segment. A commit copies or shares each page, a small mini-tree,
    ## whole. Eight leaves in pages of four nodes:
    ##
    ## ```text
    ## flat tree:  _ 1 2 3 4 5 6 7 | 8 9 10 11 12 13 14 15
    ##             internal nodes  | leaves
    ##
    ##       ┌─────────────────────────┐
    ##       │            1            │      page level 1: the root page
    ##       │  2                   3  │
    ##       └──┬───────────────────┬──┘
    ##     ┌────┴────┐         ┌────┴────┐
    ## ┌───┴───┐ ┌───┴───┐ ┌───┴───┐ ┌───┴───┐
    ## │   4   │ │   5   │ │   6   │ │   7   │
    ## │ 8   9 │ │ 10 11 │ │ 12 13 │ │ 14 15 │ page level 0: the leaf pages
    ## └───────┘ └───────┘ └───────┘ └───────┘
    ##
    ## page slots, rows bracketed:
    ##   root page:  [_ [1] [2 3]]
    ##   leaf pages: [_ [4] [8 9]]    [_ [5] [10 11]]
    ##               [_ [6] [12 13]]  [_ [7] [14 15]]
    ## ```
    ##
    ## - A box is a page: the mini-tree under one node. That node sits in
    ##   slot 1; slot 0 is unused.
    ## - A row is the nodes of a page on one Merkle level, such as `[2 3]` or
    ##   `[8 9]`. Rows are contiguous in the flat tree too, so a page copies
    ##   row by row. A row of `len` nodes starts at page slot `len`.
    ## - Pages are cut from the leaves up, in page levels of equal height.
    ##   Only the root page can be shorter, when the height does not divide
    ##   evenly.
    ## - A page level spans `log2(page size)` Merkle levels. The page size is
    ##   fixed per tree by `TreeSpec.pageNodes`, so a taller tree gets more
    ##   page levels, not taller pages.
    nodesStart: int
    dataStart: int
    height*: int
    leavesOffset*: int

  PagePos* = object
    pageLevel*: int
    index*: int

  NodeSpan* = object
    ## Half-open range `[start, stop)` of chunk indices.
    start*, stop*: int

  PageRow* = object
    node*: int ## Flat-tree index of the first node of the row.
    len*: int

func init*(
    _: type Subtree, format: TreeFormat, spec: TreeSpec, s: int): Subtree =
  case format.kind
  of HashFormat.Fixed:
    Subtree(
      nodesStart: 0,
      dataStart: format.chunkCapacity,
      height: log2trunc(uint64(format.chunkCapacity)),
      leavesOffset: 0)
  of HashFormat.Progressive:
    Subtree(
      nodesStart: spec.segmentOffset[s],
      dataStart: format.dataStart(spec),
      height: 2 * s,
      leavesOffset: progressiveSegmentStart[s])

func node(sub: Subtree, level, pos: int): int =
  if level == sub.height:
    sub.dataStart + sub.leavesOffset + pos
  else:
    sub.nodesStart + (1 shl level) + pos

func pageLevels*(sub: Subtree, spec: TreeSpec): int =
  divCeil(sub.height + 1, spec.levelsPerPage)

func topLevel*(sub: Subtree, spec: TreeSpec, pageLevel: int): int =
  ## Merkle level of the top nodes of the pages on `pageLevel`.
  max(sub.height + 1 - (pageLevel + 1) * spec.levelsPerPage, 0)

func rows*(sub: Subtree, spec: TreeSpec, pageLevel: int): int =
  sub.height + 1 - pageLevel * spec.levelsPerPage -
    sub.topLevel(spec, pageLevel)

func root*(sub: Subtree, spec: TreeSpec): PagePos =
  PagePos(pageLevel: sub.pageLevels(spec) - 1, index: 0)

func child*(sub: Subtree, spec: TreeSpec, at: PagePos, j: int): PagePos =
  PagePos(
    pageLevel: at.pageLevel - 1,
    index: (at.index shl sub.rows(spec, at.pageLevel)) + j)

func childCount*(sub: Subtree, spec: TreeSpec, at: PagePos): int =
  if at.pageLevel == 0: 0 else: 1 shl sub.rows(spec, at.pageLevel)

iterator rowsOf*(sub: Subtree, spec: TreeSpec, at: PagePos): PageRow =
  ## The rows of page `at`, top row first.
  let top = sub.topLevel(spec, at.pageLevel)
  for i in 0 ..< sub.rows(spec, at.pageLevel):
    yield PageRow(node: sub.node(top + i, at.index shl i), len: 1 shl i)

func topNode*(sub: Subtree, spec: TreeSpec, at: PagePos): int =
  sub.node(sub.topLevel(spec, at.pageLevel), at.index)

func chunksUnder*(sub: Subtree, spec: TreeSpec, at: PagePos): NodeSpan =
  ## Leaf chunks under page `at`, as chunk indices of the whole tree.
  let
    width = 1 shl (sub.height - sub.topLevel(spec, at.pageLevel))
    start = sub.leavesOffset + at.index * width
  NodeSpan(start: start, stop: start + width)

func depth*(sub: Subtree, spec: TreeSpec, at: PagePos): int =
  ## Merkle depth of the top node of `at`. Pages are cut from the leaves up,
  ## so the depth also fixes the row count: an all-zero page has the same
  ## content in every tree at the same depth.
  sub.height - sub.topLevel(spec, at.pageLevel)

func pageLevelOf(sub: Subtree, spec: TreeSpec, level: int): int =
  (sub.height - level) div spec.levelsPerPage

iterator pathTo*(sub: Subtree, spec: TreeSpec, level, pos: int): int =
  ## Child index to follow at each page level over node (`level`, `pos`),
  ## root page first.
  let pageLevel = sub.pageLevelOf(spec, level)
  for b in countdown(sub.pageLevels(spec) - 1, pageLevel + 1):
    let
      upper = pos shr (level - sub.topLevel(spec, b))
      lower = pos shr (level - sub.topLevel(spec, b - 1))
    yield lower - (upper shl sub.rows(spec, b))

func pageSlot*(sub: Subtree, spec: TreeSpec, level, pos: int): int =
  ## Slot of node (`level`, `pos`) inside the page holding it.
  let i = level - sub.topLevel(spec, sub.pageLevelOf(spec, level))
  (1 shl i) or (pos and ((1 shl i) - 1))
