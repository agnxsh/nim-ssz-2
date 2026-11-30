# nim-ssz-2

Incremental SSZ merkleization for Nim. It rehashes only changed paths in
batched SHA-256 calls, and versions of a list share unchanged data in
copy-on-write pages.

It hashes SSZ `List`, `Vector` and EIP-7916 `ProgressiveList` of `uint8`,
`uint16`, `uint32`, `uint64` and 32-byte values. A list of containers stores
the root of each element as a 32-byte leaf.

The design and the test suite follow the `silver_state_hashing` crate of the
[silver](https://github.com/gattaca-com/silver) consensus client. Roots are
checked against [nim-ssz-serialization](https://github.com/status-im/nim-ssz-serialization)
in the tests.

## How it works

### Flat tree

The tree is one flat array of 32-byte nodes. The root sits at index 1, and
node `i` has children `2i` and `2i + 1`. Each level is a contiguous slice,
and the leaves pack the values, such as four `uint64` per leaf.

A write marks its leaf. A rehash then hashes the marked ranges level by
level, from the leaves up. Writes to `l2..l5` and `l7` rehash as follows:

```text
index    1 | 2   3  | 4   5   6   7  | 8   9   10  11  12  13  14  15
node     r | a0  a1 | b0  b1  b2  b3 | l0  l1  l2  l3  l4  l5  l6  l7
written                                        *   *   *   *       *

pass 1   b1 b2 b3  <-  l2 .. l7    nodes 5..8  <- 10..16    one batched call
pass 2   a0 a1     <-  b0 .. b3    nodes 2..4  <-  4..8     one batched call
pass 3   r         <-  a0 a1       node  1     <-  2..4     one batched call
```

Each batched call hashes many pairs at once through
[hashtree](https://github.com/OffchainLabs/hashtree). Scattered writes are
gathered into groups of 16 pairs per call.

### Pages

A commit cuts the flat tree into pages. A page is the mini-tree under one
node. Pages are copy-on-write: a commit allocates pages only for the parts of
the tree that hold writes, and shares every other page with its parent. A
committed tree is a `PageTable`: one root page id per subtree.

```text
B = fork of A      A ──► R   P4  P5  P6   P7
                   B ──► R   P4  P5  P6   P7     every page shared

B writes leaf 12   the write lands in the flat tree; no page changes

B commits          B rehashes nodes 6, 3 and 1, then stores pages:
                   A ──► R   P4  P5  P6   P7
                   B ──► R'  P4  P5  P6'  P7     R' and P6' allocated
```

The page size is set per list by `TreeSpec.pageNodes`. Small pages favour
scattered writes, and large pages favour bulk rewrites.

## Use

```nim
import ssz_2

let spec = TreeSpec.init(uint64, pageNodes = 128, sszLimit = 1 shl 40)

var head = SharedList[uint64].init(spec, values).expect("fits the limit")
let root = head.hashRoot()

var fork = head.fork()
discard fork.set(7, 31_000_000_000'u64)
fork.commit()
doAssert fork.hashRoot() != root

fork.dispose()
head.dispose()
```

| Module | Content |
|---|---|
| `ssz_2/flat_tree` | `FlatTree[T]`: writes, `rehash`, `commit`, `load`, growth, migration to the progressive format |
| `ssz_2/tree_reader` | `hashRoot` and `get` over a flat tree or a committed `PageTable` |
| `ssz_2/page_pool`, `ssz_2/page_snapshot` | Single-owner storage: no reference counts, one owner frees forks against a finalized base with `promote` and `release` |
| `ssz_2/shared_list` | `SharedList[T]`: reference-counted pages with `fork` and `dispose`, for one thread |
| `ssz_2/merkle_stack`, `ssz_2/merkleize` | Streaming and one-pass roots: `MerkleStack`, `ProgressiveHasher`, `merkleize`, list, bitlist and byte list hashers, progressive containers, Merkle branch checks |
| `ssz_2/digest` | Batched SHA-256 (`hashPairs`), `zeroHashes`, `mixInLength` |
| `ssz_2/page_store` | The operations a custom page storage provides |

`Digest` is `nimcrypto`'s `MDigest[256]`, the type nim-ssz-serialization uses
for roots.

## Build and test

```sh
nimble install -y --depsOnly
nimble test    # refc and orc, hashtree and nimcrypto backends
nimble bench   # timings against HashList of nim-ssz-serialization
```

`-d:SSZ2_PREFER_HASHTREE=false` selects the pure Nim SHA-256 backend.

## License

MIT, see [LICENSE-MIT](LICENSE-MIT).
