---
title: Storage
description: "Persist agent state on local disk, in Postgres, or in S3."
sidebar:
  order: 1
---

Wardrik saves agents, conversations, triggers, events, files, tokens, and encrypted secrets in
one configured storage backend.

| Store | Location | Use for |
| --- | --- | --- |
| On disk, the default | `~/.local/share/wardrik/store`, a full copy on every node | one machine, or a cluster with a quorum |
| Postgres | one table, `wardrik_store` | persistent state independent of agent machines |
| S3 | one object per key, in a bucket | persistent state independent of agent machines; no database required |

## On disk

- Each node keeps its own copy of the whole store, and on a cluster a change to an agent's state
  waits for a majority of the nodes.
- On one machine with 4 CPUs, the disk store answered 193 replies a second at most, and Postgres
  answered 297. On three such nodes, the disk store answered 233, and Postgres answered 477. See
  [Size a machine](/run/size-a-machine/#clusters) for how this was measured.
- Give each node a fast disk with room for several times its data. The store limits its write-ahead
  logs, so a disk that is slower than the writes slows the replies down.
- Every five minutes, each node gives the disk back the space that deleted data leaves in the store's
  files. A node shrinks a file when more than a quarter of it, and more than 16 MB, is free.

## In Postgres

```yaml title="~/.config/wardrik/config.yaml"
storage:
  postgres:
    url: ${DATABASE_URL}    # postgres://user:pass@host/db
```

- The daemon creates its table on startup.
- The daemon also builds an index of the agents that aren't asleep. Each node reads the index every 30
  seconds to find agents to start again, such as those of a node that died. The daemon builds the
  index in the background, so it serves requests meanwhile.
- Use the primary, not a replica.
- Add `?ssl=true` for TLS.
- The daemon keeps 10 connections open unless the URL sets `pool_size`, such as
  `?pool_size=40`. A node that runs many agents at once writes faster with more connections. On
  a cluster of three nodes with 4 CPUs each, 256 messages at once got 384 replies a second with 10
  connections per node, and 444 replies a second with 40. See
  [Size a machine](/run/size-a-machine/#clusters) for how this was measured.
- Keep the total across nodes below the database's `max_connections`, and leave room for other
  clients and for connecting to the database yourself. Postgres allows 100 connections unless its
  settings say otherwise, so 6 nodes can keep 15 connections each. If the total is higher, Postgres
  refuses the connections over its limit. To give each node more connections, raise
  `max_connections` on the database first, or run fewer, larger nodes.
- When every connection is busy, a query waits for one. A query fails only after queries have
  waited longer than `queue_target` milliseconds throughout `queue_interval` milliseconds, and it
  has waited twice `queue_target` itself. These are 1000 and 5000 unless the URL sets them, such as
  `?queue_target=2000&queue_interval=10000`.
- `${NAME}` here resolves from the environment or the env file, not the vault.

## In S3

```yaml title="~/.config/wardrik/config.yaml"
storage:
  s3:
    bucket: wardrik
    endpoint: https://s3.us-east-1.amazonaws.com
    access_key_id: ${S3_ACCESS_KEY_ID}
    secret_access_key: ${S3_SECRET_ACCESS_KEY}
```

- Works with AWS S3, Cloudflare R2, Tigris and MinIO. R2 takes `region: auto`.
- Create the bucket first. The bucket must support conditional writes. Wardrik checks this at
  startup and doesn't start if the check fails.
- On backends that ignore conditions on deletes, such as MinIO, Wardrik marks a deleted key with an
  empty object instead of deleting it.
- S3 is slower than disk or Postgres, because every read is a request.
- On Tigris, add `headers: {x-tigris-consistent: "true"}`.
- `${NAME}` here resolves from the environment or the env file, not the vault.

## Move to a new machine

With Postgres or S3, point the new machine at the existing database or bucket. To decrypt
existing secrets, configure the same vault key:

- copy `~/.local/share/wardrik/vault_key`, or
- set the same `WARDRIK_VAULT_KEY`, or
- list the key under `vault.keys`.

## Move to another store

`wardrik dump` copies everything the store holds to a file, and `wardrik restore` fills an empty
store from it. The two stores can be of different kinds, so you can move from disk to Postgres, from
Postgres to S3, or back:

1. Stop the daemon with `wardrik stop`, so that nothing changes after the dump.
2. Run `wardrik dump wardrik.dump`.
3. Set `storage` in `config.yaml` to the new store.
4. Run `wardrik restore wardrik.dump`, then `wardrik start`.

Agents keep their IDs, conversations, files, schedules and tokens. A call that waits for approval
still waits after the move.

- `restore` refuses a store that holds anything. The old store isn't changed, so to go back, set
  `storage` to it again.
- The vault key isn't in the dump. On the same machine, the daemon keeps using its own. On a new
  machine, configure the key as [Move to a new machine](#move-to-a-new-machine) describes.
- For a cluster that keeps its store on disk, run `dump` while the cluster runs. You can't restore
  into such a cluster, because every write needs a majority of the cluster's nodes, and `restore`
  opens the store on one node. To restore, remove `cluster` from `config.yaml` and restore on one
  node, or restore into Postgres or S3.

## Details

- `wardrik doctor` checks that the Postgres host or the S3 endpoint is reachable. It doesn't
  authenticate.
- With the store on disk, `wardrik doctor` says how much room the disk has left. It warns when 80% of
  the disk is in use, and fails when 95% is.
- When the disk is full, requests that write return `500`, and the daemon can stop. Free some space,
  and then start the daemon if it stopped. The daemon opens the store again with its agents. Don't
  delete the data directory, even if the log says to wipe it: the store logs that message when it
  can't read its files on a full disk.
- `WARDRIK_DATA_DIR` sets the disk store's path.
