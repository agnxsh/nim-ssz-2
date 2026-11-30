{.push raises: [].}

## SSZ Merkle roots for the large lists of an Ethereum beacon state.
##
## A list is stored as one flat array of hashes, `FlatTree`. Writes mark
## their chunks, and a rehash hashes only the marked paths, one level at a
## time. A commit cuts the array into copy-on-write pages, so every version
## of the list shares the pages it did not write.
##
## Hashing never decides who owns a page: it reaches pages only through the
## operations listed in `ssz_2/page_store`. Two storages implement them:
##
## * `PagePool` with `PageSnapshot`: one owner, with forks freed explicitly
##   against a finalized base
## * `SharedList`: reference-counted pages shared by any number of forks

import
  ./ssz_2/[
    digest, flat_tree, merkle_stack, merkleize, page_pool, page_snapshot,
    page_table, progressive, scalar, shared_list, tree_format, tree_reader]

export
  digest, flat_tree, merkle_stack, merkleize, page_pool, page_snapshot,
  page_table, progressive, scalar, shared_list, tree_format, tree_reader
