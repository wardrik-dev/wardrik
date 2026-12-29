---
title: Run a cluster
description: "Distribute agents across multiple nodes and recover work when a node fails."
sidebar:
  order: 2
---

Run multiple Wardrik daemons as a cluster. Each agent runs on one node, but any node can handle
API requests for it. If a node fails, surviving nodes restart its agents. Pending approvals remain pending.

```yaml title="~/.config/wardrik/config.yaml"
cluster:
  nodes: [a, b, c]
agents:
  max_per_node: 5000
```

## Spread agents

New agents and agents recovering from a failed node start on the node with the most available capacity.

```yaml title="~/.config/wardrik/config.yaml"
agents:
  max_per_node: 5000   # agents and conversations a node runs
  max_memory: 85       # percent of the machine's memory; 85 unless set
  max_cpu: 90          # percent of its CPU
  hibernate_after: 60  # seconds idle before an agent frees unused memory
```

- [Size a machine](/run/size-a-machine/) helps you choose these numbers.
- A node at `max_per_node`, or above `max_memory` or `max_cpu`, accepts no new agents.
- Reserve capacity for failover. Three nodes with a 5,000-agent limit each can support 10,000
  agents after one node fails.
- Running agents stay where they are. `wardrik agent move AGENT NODE` moves one.
- Nodes on one machine share its memory and CPU, so only `max_per_node` spreads agents between
  them.
- `wardrik reload` applies changes.

| Three nodes on one machine, `max_per_node: 15` | a | b | c |
| --- | --- | --- | --- |
| After 30 agent files are defined | 1 | 14 | 15 |
| 47 s after `kill -9` of c | 15 | 15 | 0 |

Placement uses load updates received every 10 seconds. A burst of new agents can fill one node
before agents are assigned to the next.

## Move an agent

Moving an agent copies none of its data. The node that holds the agent saves its state and stops
it. The new node then reads that state from the store and starts the agent.

| Store | Where the new node reads the agent's state |
| --- | --- |
| On disk | from its own disk, because every node keeps a copy of the whole store |
| Postgres | from the database, in one query |
| S3 | from the bucket, in one request for each key |

- On disk, each node writes every change to its own copy, and a change to an agent's state waits
  for a majority of the nodes to accept it. More nodes add memory and room for failover, but they
  don't add disk space or writes a second.
- On three nodes on disk, 64 agents that received messages back to back were moved every 2
  seconds for 2 minutes. 3,781 moves finished, 5 failed with `503`, and a move took 13 ms at the
  median. See [Size a machine](/run/size-a-machine/#clusters) for how this was measured.
- With Postgres or S3, nodes share one store, so the store's own limits apply instead.

## On one machine

Use short node names for a cluster on one machine. They share the config, the cookie, the vault key and the
HTTP API's port. Each keeps its own store and logs under `nodes/<name>/`.

```sh
wardrik start --node a
wardrik start --node b
wardrik start --node c
wardrik status
```

```text
Wardrik runs at http://127.0.0.1:4747.
NODE                 AGENTS
wardrik_a@localhost  12
wardrik_b@localhost  11
wardrik_c@localhost  12
0 asleep
```

- The first node to start listens on the HTTP port. Another takes it over when that one stops.
- `wardrik logs --node b` shows one node's log.
- `wardrik service install --node a` installs each node as an instance of `wardrik@.service`.

## On three machines

Three machines with the default disk store keep your agents running when one machine fails. You
don't need a database. The machines need a private network that encrypts, such as Tailscale or
WireGuard, because nodes talk to each other without encryption.

These steps start a new cluster on machines whose private addresses are `100.64.0.1`, `100.64.0.2`
and `100.64.0.3`.

1. Install Wardrik on each machine, and don't start it yet. See [Install](/getting-started/install/).
2. Make the two secrets that all machines share. Run this once, and keep the output in your password
   manager:

   ```sh
   echo "RELEASE_COOKIE=$(openssl rand -hex 32)"
   echo "WARDRIK_VAULT_KEY=$(openssl rand -base64 32)"
   ```

3. Write the same nodes to `config.yaml` on each machine:

   ```yaml title="~/.config/wardrik/config.yaml"
   cluster:
     nodes: [wardrik@100.64.0.1, wardrik@100.64.0.2, wardrik@100.64.0.3]
   ```

4. Write the `env` file on each machine. Use the machine's own address in the first two lines, and
   the same two secrets everywhere:

   ```sh title="~/.config/wardrik/env"
   WARDRIK_NODE=wardrik@100.64.0.1
   WARDRIK_DIST_INTERFACE=100.64.0.1
   WARDRIK_DIST_EXPOSED=1
   RELEASE_COOKIE=...
   WARDRIK_VAULT_KEY=...
   ```

5. Run `chmod 600 ~/.config/wardrik/env` on each machine. Anyone who has the cookie and reaches a node
   can run code on it.
6. Copy your agent files and policies to each machine.
7. Run `wardrik start` on each machine. The command returns before the node is ready, and the first
   node answers once a second node is up.
8. Run `wardrik status` on any machine. The output lists the three nodes.

To replace a machine, set up the new one with the old machine's address, `config.yaml` and `env`, and
start it with an empty data directory. The node copies the store from the other two. While one
machine is down, the other two carry on.

## Node names and settings

Name one node per machine, or find them by DNS:

```yaml title="~/.config/wardrik/config.yaml"
cluster:
  nodes: [wardrik@box1, wardrik@box2, wardrik@box3]
# or
cluster:
  dns: wardrik.internal   # a node named wardrik@ADDRESS at each A and AAAA record
  size: 3
```

Set each machine's node name, and the address other nodes reach it on, in its `env` file:

```sh title="~/.config/wardrik/env"
WARDRIK_NODE=wardrik@box1
WARDRIK_DIST_INTERFACE=100.64.0.1     # this machine's address on the private network
WARDRIK_DIST_EXPOSED=1
RELEASE_COOKIE=...                    # the same on every node
```

- `WARDRIK_DIST_INTERFACE` takes an IPv4 address, or an Erlang address tuple such as
  `{100,64,0,1}`.
- Give every node the same vault key, agent files and policies.
- On Kubernetes, the Helm chart sets all of this. See [Run on Kubernetes](/run/kubernetes/).
- Open epmd's port, 4369, and each node's distribution port between the machines.
- Nodes talk to each other over Erlang distribution, which isn't encrypted. Anyone who reaches a
  node and has the cookie can run code on it. Run nodes on a private network that encrypts, such as Tailscale or WireGuard. See
  [Security](/run/security/#distribution).
- Nodes not listed in `cluster.nodes` cannot start.

## Storage and quorum

| Store | Startup requirement | State survives |
| --- | --- | --- |
| Local disk (default) | a majority of nodes | loss of individual nodes; requires surviving disks |
| [Postgres](/run/storage/#in-postgres) | database available | replacement of all agent nodes |
| [S3](/run/storage/#in-s3) | bucket available | replacement of all agent nodes |

- With local storage, writes require a majority of nodes. A three-node cluster tolerates one
  failure; a two-node cluster cannot. Startup waits up to an hour for a majority.
- In Postgres or S3, each node starts on its own and carries on while any node is up.

| Three nodes on one machine, 6 agents | On disk | S3 (MinIO, two nodes) |
| --- | --- | --- |
| First node answers | once a second node is up | 3 s, alone |
| HTTP after `kill -9` of the node holding the port | 0.9 s | — |
| Agents running again after `kill -9` | 51 s | 51 s |

Surviving nodes check for agents to recover every 30 seconds.

On three nodes on disk, `kill -9` stopped a node that held 600 awake agents. The first of them
answered on another node after 25 s, half of them within 42 s, and all of them within 94 s.

## Model limits

The [model gateway](/run/model-gateway/) counts limits on each node. Divide each provider's quota
between the nodes.
