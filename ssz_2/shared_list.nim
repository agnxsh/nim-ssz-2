{.push raises: [].}

import ./[shared_pool, tree_reader]

export shared_pool, tree_reader

type
  ListError* {.pure.} = enum
    OutOfBounds ## The index lies at or past the length of the list.
    Full        ## The list holds as many values as its SSZ limit allows.

  Spare[T] = object
    ## `flat` matches `table`, which holds one reference per root.
    flat: ref FlatTree[T]
    table: PageTable

  ListPool[T] = ref object
    ## The pages of a list and its forks, and the flat tree of their latest
    ## commit. The spare lets the first write of a fork reload only the pages
    ## that changed.
    pages: SharedPool
    spare: Opt[Spare[T]]

  SharedList*[T: SszScalar] = object
    ## A list whose committed tree lives in reference-counted pages.
    ##
    ## Writes go to a private flat tree. `commit` hashes them, shares the
    ## pages they did not touch, and parks the flat tree for the following
    ## writer among the forks.
    ##
    ## `fork` yields an independent list sharing every committed page, and
    ## `dispose` returns the pages of a list to the pool. A plain assignment
    ## of a list takes no page references, so each list value obtained from
    ## `init` or `fork` is disposed exactly once.
    pool: ListPool[T]
    spec: TreeSpec
    table: PageTable ## Holds one reference per root.
    flat: ref FlatTree[T] ## Matches `table` outside its uncommitted writes.

func retain(pool: ListPool, table: PageTable) =
  for s in 0 ..< table.rootCount:
    pool.pages.retain(table.root(s))

func release(pool: ListPool, table: PageTable) =
  for s in 0 ..< table.rootCount:
    pool.pages.release(table.root(s))

func park[T](pool: ListPool[T], flat: ref FlatTree[T], table: PageTable) =
  pool.retain(table)
  if pool.spare.isSome:
    pool.release(pool.spare.get.table)
  pool.spare = Opt.some(Spare[T](flat: flat, table: table))

func flatTreeFor[T](
    pool: ListPool[T], spec: TreeSpec, table: PageTable): ref FlatTree[T] =
  if pool.spare.isNone:
    let flat = new FlatTree[T]
    flat[] = FlatTree[T].init(spec)
    flat[].load(pool.pages, PageTable(), table)
    return flat
  let spare = pool.spare.get
  pool.spare = Opt.none(Spare[T])
  spare.flat[].load(pool.pages, spare.table, table)
  pool.release(spare.table)
  spare.flat

func holdsWrites(list: SharedList): bool =
  # An append of a zero value writes no chunk, so the length counts too.
  list.flat != nil and
    (list.flat[].hasWrites or list.flat[].len != list.table.len)

func init*[T](
    _: type SharedList[T], spec: TreeSpec, values: openArray[T],
    format = HashFormat.Fixed): Result[SharedList[T], ListError] =
  ## A committed list of `values`.
  if values.len > spec.sszLimit:
    return err(ListError.Full)
  let
    pool = ListPool[T](pages: SharedPool.init(spec.pageNodes))
    flat = new FlatTree[T]
  flat[] = FlatTree[T].fromValues(spec, values.len, values, format)
  var list = SharedList[T](pool: pool, spec: spec, flat: flat)
  flat[].commit(pool.pages, list.table, Opt.none(PageTable))
  ok(list)

func len*(list: SharedList): int =
  if list.flat != nil: list.flat[].len else: list.table.len

func isCommitted*(list: SharedList): bool =
  not list.holdsWrites

func get*[T](list: SharedList[T], idx: int): Opt[T] =
  if idx < 0 or idx >= list.len:
    return Opt.none(T)
  if list.flat != nil:
    Opt.some(list.flat[][idx])
  else:
    Opt.some(list.table.get(list.spec, list.pool.pages, T, idx))

iterator items*[T](list: SharedList[T]): T =
  for idx in 0 ..< list.len:
    if list.flat != nil:
      yield list.flat[][idx]
    else:
      yield list.table.get(list.spec, list.pool.pages, T, idx)

func flatMut[T](list: var SharedList[T]): ref FlatTree[T] =
  if list.flat == nil:
    list.flat = list.pool.flatTreeFor(list.spec, list.table)
  list.flat

func set*[T](list: var SharedList[T], idx: int, v: T): Result[void, ListError] =
  if idx < 0 or idx >= list.len:
    return err(ListError.OutOfBounds)
  list.flatMut()[][idx] = v
  ok()

func add*[T](list: var SharedList[T], v: T): Result[void, ListError] =
  ## Append `v`. An append past the capacity grows the tree with copies and a
  ## single hash.
  doAssert list.spec.isList, "a vector has fixed length"
  if list.len >= list.spec.sszLimit:
    return err(ListError.Full)
  list.flatMut()[].add v
  ok()

func format*(list: SharedList): HashFormat =
  if list.flat != nil: list.flat[].format.kind else: list.table.format.kind

func migrateToProgressive*(list: var SharedList) =
  ## Switch the list to EIP-7916 progressive hashing.
  doAssert list.spec.isList, "a vector keeps the fixed format"
  list.flatMut()[].migrateToProgressive()

func commit*(list: var SharedList) =
  ## Hash the writes and commit them into the pool, sharing every page they
  ## did not touch. The flat tree is parked for the following writer.
  if list.flat == nil:
    return
  let flat = list.flat
  if list.holdsWrites:
    flat[].rehash()
    var table: PageTable
    flat[].commit(list.pool.pages, table, Opt.some(list.table))
    list.pool.release(list.table)
    list.table = table
  list.flat = nil
  list.pool.park(flat, list.table)

func hashRoot*(list: SharedList): Digest =
  ## SSZ `hash_tree_root` of a committed list.
  doAssert list.isCommitted, "hashRoot follows commit"
  if list.flat != nil:
    list.flat[].hashRoot()
  else:
    list.table.hashRoot(list.spec, list.pool.pages)

func appendSsz*[T](list: SharedList[T], output: var seq[byte]) =
  ## Append the SSZ bytes of every value.
  if list.flat != nil:
    list.flat[].appendSsz(output)
  else:
    list.table.appendSsz(list.spec, list.pool.pages, sizeof(T), output)

func fork*[T](list: SharedList[T]): SharedList[T] =
  ## An independent list with the same content. It shares every committed
  ## page; uncommitted writes are copied along with their flat tree.
  list.pool.retain(list.table)
  var forked = SharedList[T](
    pool: list.pool, spec: list.spec, table: list.table)
  if list.holdsWrites:
    forked.flat = new FlatTree[T]
    forked.flat[] = list.flat[]
  forked

func dispose*(list: var SharedList) =
  ## Release the pages of the list. A page that no list and no parent page
  ## references is freed, and releases its child pages in turn.
  list.pool.release(list.table)
  list.table = PageTable()
  list.flat = nil

func referencedPages*(list: SharedList): int =
  ## Pages of the shared pool holding at least one reference, counting the
  ## zero pages and the parked flat tree of the latest commit.
  list.pool.pages.referencedPages
