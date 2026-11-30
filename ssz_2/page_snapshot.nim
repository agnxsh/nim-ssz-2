{.push raises: [].}

import ./[page_pool, tree_reader]

export page_pool, tree_reader

type PageSnapshot* = object
  ## A committed version of a tree in a `PagePool`.
  ##
  ## Ownership: the base owns every page reachable from its roots, and a fork
  ## owns exactly the pages its commit allocated.
  table: PageTable
  allocated: seq[AllocatedPage]

func fromTree*(
    _: type PageSnapshot, tree: var FlatTree,
    pool: var PagePool): PageSnapshot =
  ## `tree` committed as a base, which owns every page.
  var snapshot: PageSnapshot
  tree.commit(pool, snapshot.table, Opt.none(PageTable))
  snapshot

func commit*(
    snapshot: var PageSnapshot, tree: var FlatTree, pool: var PagePool,
    parent: PageSnapshot) =
  ## Commit `tree` over `parent` as a fork owning the pages it allocates.
  doAssert snapshot.allocated.len == 0, "snapshot was released before reuse"
  tree.commit(pool, snapshot.table, Opt.some(parent.table), snapshot.allocated)

func table*(snapshot: PageSnapshot): lent PageTable =
  snapshot.table

func ownsPages*(snapshot: PageSnapshot): bool =
  snapshot.allocated.len > 0

func promote*(
    base: var PageSnapshot, spec: TreeSpec, pool: var PagePool,
    winner: PageSnapshot) =
  ## Make this base the tree of `winner`, freeing the base pages the winner
  ## does not share.
  let
    format = base.table.format
    sameFormat = format == winner.table.format
  for s in 0 ..< format.subtreeCount:
    let
      sub = Subtree.init(format, spec, s)
      kept =
        if sameFormat and s < winner.table.rootCount:
          Opt.some(winner.table.root(s))
        else:
          Opt.none(PageId)
    pool.freeUnshared(spec, sub, sub.root(spec), base.table.root(s), kept)
  base.table = winner.table

func release*(
    fork: var PageSnapshot, spec: TreeSpec, pool: var PagePool,
    base: PageSnapshot) =
  ## Free the pages this fork allocated, except those `base` holds.
  ## Idempotent, as the list of allocated pages is cleared. The table stays,
  ## so the roots keep naming valid page ids.
  let sameFormat = fork.table.format == base.table.format
  for page in fork.allocated:
    if not sameFormat or
        base.table.pageOf(spec, pool, int(page.topNode))[0] != page.id:
      pool.freePage(page.id)
  fork.allocated.setLen(0)
