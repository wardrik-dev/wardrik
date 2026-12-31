---
title: Size a machine
description: "Choose a machine for the agents you run, and set how many each node takes."
sidebar:
  order: 1.5
---

Agents spend most of their time waiting for models, so one machine runs many of them. Memory sets
how many agents a node keeps awake. CPU sets how many replies a node finishes each second.

[Wardrik Cloud](https://cloud.wardrik.tech) runs the machine for you.

## Choose a size

One machine with 4 CPUs and 16 GB served 6,000 people who chatted at the same moment. Over 10
minutes, all 59,879 of their messages got a reply, and 95% of the replies started within 1 second.

- Each person had an agent of their own and sent one message a minute. Each reply streamed for 10
  seconds and called no tools.
- The node stored its records in Postgres, and `max_per_provider` was `1024`.
- With the default [disk store](/run/storage/), three such machines also served 6,000 people, and 95%
  of the replies started within 1 second. One machine served them too, and its replies started after
  2.8 seconds at the median.
- [People chatting at the same moment](#people-chatting-at-the-same-moment) describes the test.

### Set how many model calls run at once

A node calls one provider up to 64 times at once unless you raise
[`max_per_provider`](/run/model-gateway/#settings). When every call is in use, new messages wait for
one to end. This setting usually limits a node before its CPUs do, because replies from real models
take several seconds.

| `max_per_provider` | People who each send a message a minute, with 10-second replies |
| --- | --- |
| `64`, the default | about 380 |
| `256` | about 1,500 |
| `1024`, the most | about 6,100 |

- To work out the number for your app, multiply `max_per_provider` by 60, and divide the result by
  the seconds that a reply takes. If your people send a message every 2 minutes, double it.
- The numbers in the table are calculated. Only 6,000 people at `1024` was measured.
- The limit applies to each provider on each node. Your provider must also allow that many calls.
- A reply that calls tools calls the model more than once, so count the seconds of all its calls.

```yaml title="~/.config/wardrik/config.yaml"
models:
  gateway:
    max_per_provider: 1024
```

### Compare machines

This table compares machines by the work their CPUs can do. The numbers come from the
[measurements](#measurements) below, where the test model answered in 0.5 seconds.

| Machine | Replies a second, with the 95th percentile under 1.1 s | Most replies a second |
| --- | --- | --- |
| 2 CPUs, 8 GB | 175 | 212 |
| 4 CPUs, 16 GB | 279 | 297 |
| 8 CPUs, 32 GB | 415 | 518 |
| [A cluster](/run/cluster/) | see [Clusters](#clusters) | |

- These rows come from nodes that stored their records in Postgres. A node with 4 CPUs that kept
  its records in the default [disk store](/run/storage/) answered 193 replies a second at most.
  [Clusters](#clusters) has its other figures.
- A node stops waking agents when 85% of the machine's memory is in use. Memory the system can
  reclaim, such as its file cache, counts as free. The node keeps running the agents it has, and
  a message to a sleeping agent returns `503` until memory frees up. To change the limit, set
  `max_memory`.
- In a container or a Kubernetes pod with a memory limit, `max_memory` still measures the memory
  of the whole machine, not the limit. Set `max_per_node` there, so that the container stays under
  its limit. [Kubernetes pods](#kubernetes-pods) shows how to choose the number.
- An agent that stays idle for [`idle_timeout`](/reference/config/), 15 minutes unless set, goes to
  sleep. A sleeping agent keeps only a small record in memory and wakes when something asks it.
  You can have many more agents than a machine keeps awake.
- `max_per_node` limits the number of agents and conversations a node runs, whether they're busy
  or idle. It has no default.

```yaml title="~/.config/wardrik/config.yaml"
agents:
  max_memory: 85
```

## Estimate memory

Plan for 330 MB for the daemon. Then add the agents that are awake and the replies that are
streaming at the same time.

| What | Memory |
| --- | --- |
| A sleeping agent | about 4 KB when the node starts, and up to 11 KB in a node that has run for a while |
| An awake agent with a short conversation, about 12 messages | about 0.8 MB |
| An awake agent with a long conversation, 200 messages | 1.3 to 2.5 MB |
| A reply that streams to an app, with its agent awake | about 1.4 MB |

- A node that started with 75,000 sleeping agents used 550 to 710 MB. A minute and a half later,
  with no work, it used up to 1.1 GB, because the runtime keeps memory that it has used once.
  Plan for 75,000 sleeping agents per GB.
- The figures for awake agents were measured 25 to 30 seconds after each agent answered a message.
  They include memory that the runtime had freed but not yet reused.
- An agent's conversation stops growing in memory when [compaction](/reference/agent-files/#compaction)
  summarises it. Compaction runs when the conversation reaches half of the model's context window.
- For example, 1,000 awake agents with long conversations and 200 streaming replies need about
  330 MB + 2,500 MB + 280 MB, or 3.1 GB.
- Leave room for the programs your agents start, such as MCP servers. They can use more memory
  than the agents do.
- To lower memory use, shorten `idle_timeout`.

## Estimate CPU

In the measurements, a reply took 10 to 16 ms of a CPU core on the node. Postgres used 5 to 8 ms
of CPU for each reply. The rest of the time, the agent waits for its model.

A tool turn that a connected tool worker answers took 22 to 24 ms of the nodes' CPU. That cost
stayed the same with 1, 1,000 or 10,000 workers connected.

A node makes up to 64 calls to one provider at the same time, and the others wait their turn.
Agents that use several providers wait less. If your provider allows more calls at once, raise
[`max_per_provider`](/run/model-gateway/#settings), up to 1024. Each call that streams holds
memory, so leave memory for them.

The HTTP API's port queues up to 4096 connections that the node hasn't accepted yet. When more
clients connect at the same moment to a node whose CPUs are busy, some connections are reset.
Linux lowers the queue to `net.core.somaxconn`, which is 4096 on kernels since 5.4. On an older
kernel, raise `net.core.somaxconn` to 4096 on the host.

### Idle CPU

When the daemon's schedulers run out of work, they sleep at once instead of spinning for a short
while to wait for more. Spinning saves a little time when work arrives in bursts, but each brief
wake-up, such as a connection's ping, then costs CPU, and on a machine with shared vCPUs that CPU
comes from your neighbours. Three nodes on the desktop host in [Measurements](#measurements), each
in its own container limited to 4 CPUs and 16 GB and storing in Postgres, had 10,000 connected
tool workers that each ping every 15 seconds and no other work. The three nodes used 0.47 cores
in all with spinning and 0.20 cores without it. With no workers connected, they used 0.25 and
0.14 cores. Each figure is the nodes' CPU time over 120 seconds, read from their control groups.

If you want the shortest reply times under bursty load and don't mind the idle CPU, set
`ERL_FLAGS` when you start the daemon to turn spinning back on. Values in `ERL_FLAGS` take the
place of the daemon's own:

```sh
ERL_FLAGS="+sbwt medium +sbwtdcpu short +sbwtdio short" wardrik serve
```

## Estimate storage

In Postgres, plan for about 5 KB for each reply that calls no tools. A reply saves about 5 events,
and each event takes about 0.9 KB with its share of the indexes and the saved conversations.
Replies that call tools save more events, and long messages make larger ones.

| Replies a day | Events kept for 30 days | Storage |
| --- | --- | --- |
| 10,000 | 1.6 million | about 1.4 GB |
| 100,000 | 16 million | about 14 GB |
| 2 million | 310 million | about 280 GB |

- The numbers in the table are calculated from the measured size of
  [a large Postgres table](#a-large-postgres-table), whose messages were short.
- The daemon deletes events once they are older than [`retention`](/run/security/#retention), which
  is 30 days by default. To need less storage, set a shorter `retention`.
- `retention` doesn't delete the saved conversations. They stay until you clear or remove them, so
  the storage they need grows with the number of conversations.
- You don't need to partition the table. In a test of Postgres alone, one table with 400 million
  events and 4 million conversations served over 1,000 replies a second. A table of 100 million
  events that was split into 32 hash partitions served less than a fifth as many replies a second as
  one table.

## Read history a page at a time

An app that reads the whole timeline of a long conversation on every page view spends most of a
node's CPU on those reads. Read the newest page with `limit`, and read older pages with `before`
when the person scrolls up. The [HTTP API reference](/reference/http-api/#read-a-timeline) describes
both parameters.

The SDKs read one page by default. `agent.timeline()` reads the newest 20 items in TypeScript,
Python and Ruby, and `limit` sets another page size. A page's `more` is `true` when older items
exist, and `before`, the ID of the page's first item, reads the page before it. To read every page,
loop over `agent.eachTimelinePage()` in TypeScript or `agent.each_timeline_page()` in Python and
Ruby. The [Rails chat example](https://github.com/wardrik-dev/wardrik/tree/main/examples/ruby/rails-chat)
reads 20 messages at a time and shows an Older messages link while `more` is `true`.

| Timeline read, 32 at a time, on 8 CPUs | Reads a second | Median time |
| --- | --- | --- |
| 12 messages, whole timeline | 915 | 17 ms |
| 12 messages, `limit=20` | 967 | 15 ms |
| 200 messages, whole timeline | 96 | 287 ms |
| 200 messages, `limit=20` | 581 | 25 ms |

## Kubernetes pods

Set `resources.limits.memory` on every pod, and set `agents.max_per_node` so that the agents fit in
that limit. You can't rely on `max_memory` in a pod, because `max_memory` measures the memory of the
whole Kubernetes node, not the pod's limit.

To choose `max_per_node`, subtract 330 MB for the daemon and the memory for streaming replies from
the pod's limit. Then divide the rest by the memory of one awake agent from
[Estimate memory](#estimate-memory). For example, a pod with a 2 GB limit, 200 streaming replies
and long conversations fits about 550 awake agents and conversations:

```yaml title="values.yaml"
config:
  agents:
    max_per_node: 550
```

[Run on Kubernetes](/run/kubernetes/#memory-limits) covers the rest of the pod's settings.

## Measurements

These figures come from main, built from source after daemon 0.1.42: commit `f51c0088` for the nodes
with 4 and 8 CPUs, and commit `f920c49d` for the node with 2 CPUs, the cluster and the tool workers.
The model was a test server that speaks the OpenAI chat API and answers after a fixed delay. Except
in the disk columns of [Clusters](#clusters) and in [Clusters on Fly.io](#clusters-on-flyio), every
agent stored its records in Postgres 17.11. The store held 75,000 agents and about 95,000
conversations. Memory is the node container's memory, read from its control group. CPU is the
container's CPU time from the same control group.

### One node

The host was an AMD Ryzen AI Max+ 395 with 16 cores, 32 threads and 94 GB of memory. Each node ran
in a container limited to the CPUs and memory in the table. Postgres ran in its own container,
limited to 4 CPUs and 16 GB, with its data on an NVMe drive that nothing else used. The load
generator ran on the same host too. Other work on the host kept its load average between 4 and 25
during most runs, with short peaks near 60. The wake on 4 CPUs overlapped such a peak and was
repeated. The 8 CPU reply rates and the wake times on 2 and 4 CPUs were checked against
the build of the previous figures, run back to back on the same host, and matched it.

| | 2 CPUs, 8 GB | 4 CPUs, 16 GB | 8 CPUs, 32 GB |
| --- | --- | --- | --- |
| Memory at start, with 75,000 sleeping agents | 554 MB | 675 MB | 711 MB |
| Time from start to ready, with 75,000 sleeping agents | 1.6 s | 1.8 s | 1.3 s |
| Replies a second, with the 95th percentile under 1.1 s | 175 | 279 | 415 |
| Median and 95th percentile at that rate | 0.70 s, 0.99 s | 0.65 s, 1.00 s | 0.56 s, 0.94 s |
| Most replies a second | 212 | 297 | 518 |
| Streams that finished, of 4,096 started at once | 4,096 | 4,096 | 4,096 |
| 2,000 sleeping agents woken at once, 4 s model: median, 95th percentile | 10.3 s, 15.9 s | 7.5 s, 11.5 s | 6.6 s, 10.6 s |
| Typical app processes | 8 | 24 | 48 |
| Chatty app processes | 4 | 8 | 16 |
| What ran out first | node CPU | node CPU | node CPU |

- **Replies:** apps sent messages to agents with short conversations, from 32 to 2,048 at once,
  and the model answered after 0.5 s. The time runs from the message to the finished reply.
- **Streams:** each stream received 60 pieces of text over 30 s. A node streamed up to 1,024
  replies from one provider at a time, which is the most `max_per_provider` allows, and the
  other streams waited for a place. Every stream started with its agent asleep. On every size,
  all 4,096 streams finished, and no message returned `503`.
- **App processes:** each column shows the most app processes that the node served while the
  95th percentile of a message's reply time stayed within 25% of its time on an idle node. The
  next section defines the two kinds of process.

### People chatting at the same moment

This test ran on the host from [One node](#one-node), with the published image of daemon 0.1.47. The
node and Postgres were each limited to 4 CPUs and 16 GB, the node kept 40 connections to Postgres,
and `max_per_provider` was `1024`. Each person had an agent of their own, whose conversation started
with 6 messages and their replies, and sent a message every 48 to 72 seconds. The test model sent
the first piece of a reply after 0.5 seconds, and 95 pieces in all over 10 seconds. The SDK's retries
were turned off. The host's load average was between 5 and 12.

| | 3,000 people | 6,000 people | 9,000 people, with the queue fix |
| --- | --- | --- | --- |
| Measured for | 3 minutes | 10 minutes | 3 minutes |
| Messages that finished, of those sent | 8,988 of 8,988 | 59,879 of 59,879 | 23,301 of 23,301 |
| Time to the first piece: median, 95th percentile | 0.61 s, 0.61 s | 0.61 s, 0.97 s | 66 s, 79 s |
| Node CPU, on average | 1.5 of 4 CPUs | 2.7 of 4 CPUs | 3.6 of 4 CPUs |
| Most memory the node used | 2.8 GB | 5.7 GB | 10.6 GB |

- 6,000 people kept about 1,000 replies streaming at once, which is close to the limit of 1,024.
- 9,000 people need about 1,500 replies at once, so messages waited about a minute for their turn.
  To serve more people than one node can, add nodes or shorten the replies.
- On daemon 0.1.47, 10,425 of 23,721 messages failed with 9,000 people, because thousands of waiting
  calls slowed the model gateway down. wardrik_gateway 0.1.4 fixes this. The 9,000 people column ran
  the 0.1.47 image with that fix. With the fix, 6,000 people had the same times as without it.

#### With the disk store

The same test ran on nodes that kept their records in the default [disk store](/run/storage/), on an
NVMe drive. Each node had 4 CPUs and 16 GB, and ran an image built from the code of daemon 0.1.48.
On three nodes, a third of the people talked to each node.

| | One node, 6,000 people | Three nodes, 6,000 people | Three nodes, 12,000 people |
| --- | --- | --- | --- |
| Measured for | 3 minutes | 2 minutes | 2 minutes |
| Messages that finished, of those sent | 18,001 of 18,001 | 11,974 of 11,974 | 14,815 of 19,735 |
| Time to the first piece: median, 95th percentile | 2.84 s, 4.43 s | 0.61 s, 0.63 s | 9.4 s, 56 s |
| CPU of each node, on average | 2.8 of 4 CPUs | 2.0 to 2.7 of 4 CPUs | 3.9 to 4.0 of 4 CPUs |
| Written to disk by each node | 214 MB/s | 196 to 207 MB/s | 310 to 327 MB/s |

- 5 of the 11,974 replies on three nodes finished without sending their pieces to the caller.
- 12,000 people were too many for three nodes. The nodes had no CPU left, and 25% of the messages
  failed. No test ran between 6,000 and 12,000 people.
- The three nodes shared one drive, so together they wrote about 600 MB/s to it. A cloud volume that
  writes more slowly than these numbers serves fewer people.

### App processes

An app process is one web server or background worker process that talks to the deployment over
HTTP. The measurements use two kinds:

- **A typical process** serves 32 people at once. Each person loads a page every 1 to 3 seconds,
  and each page load reads the conversation's whole timeline and its waiting calls. One page load in
  four sends a message. One message in ten makes the agent call a tool that waits for approval,
  and the process approves or denies it. Conversations have 10 to 15 messages. The model streams a
  2-second answer, and each tool step takes 0.5 s. One process sends about 3 messages and loads
  about 13 pages a second.
- **A chatty process** serves 8 people at once. Each person sends a message that makes the agent
  call 2 to 5 tools, and one message in three waits for an approval first. While the reply runs, the
  process reads the whole timeline and the waiting calls every second. Conversations have 200
  messages. One process sends about 2 messages a second.

For your own app, compare its messages and timeline reads with these two. An app that reads the
timeline a page at a time serves more processes than the chatty row shows.
[Read history a page at a time](#read-history-a-page-at-a-time) describes how.

### Clusters

Each node ran in a container limited to 4 CPUs and 16 GB, on the host from [One node](#one-node).
In the Postgres columns, Postgres 17.11 ran in its own container, limited to 4 CPUs and 16 GB,
with its data on an NVMe drive that nothing else used. Each node of the Postgres cluster kept 40
connections to Postgres, with `?pool_size=40`. The 1 node Postgres column is the node with 4 CPUs
from [One node](#one-node), which kept the default 10 connections.

In the disk columns, each node kept its own copy of the store on the default
[disk store](/run/storage/), on the same NVMe drive. These columns come from main at commit
`a54e9151`. The 3 node disk cluster held 20,000 sleeping agents, 4,096 agents with conversations
of 10 messages and 512 agents with conversations of 200 messages. The host's load average was
between 2 and 22 during these runs.

| | 1 node, Postgres | 3 nodes, Postgres | 1 node, disk | 3 nodes, disk |
| --- | --- | --- | --- | --- |
| Replies a second, 128 at once: rate, median, 95th percentile | 195, 0.66 s, 0.92 s | 243, 0.52 s, 0.58 s | 193, 0.65 s, 0.96 s | 187, 0.66 s, 1.02 s |
| Most replies a second | 297 | 477 | 193 | 233 |
| Typical app processes, in all | 24 | 32 | not measured | 16 |
| Typical app processes, per node | 24 | 11 | not measured | 5 |
| Chatty app processes, in all | 8 | 16 | not measured | 8 |
| Chatty app processes, per node | 8 | 5 | not measured | 3 |
| What ran out first | node CPU | Postgres CPU | node CPU | node CPU, and the store's writes |

- Three nodes on Postgres answered 1.6 times as many replies a second as one node. At the most
  replies a second, Postgres used 85% to 95% of its 4 CPUs. Give a cluster a larger database
  before you add nodes for more replies a second.
- Three nodes on disk answered 1.2 times as many replies a second as one node on disk. Every node
  writes every change to its own copy, and a change to an agent's state waits for a majority of
  the nodes. At the most replies a second, the busiest node used 95% of its 4 CPUs. When typical
  app processes went past 16, each node's CPU was 50% to 60% busy, and the process that writes one
  part of the store on a node had more than 1,600 writes waiting. For more
  replies a second on a cluster, store its records in Postgres.
- Chatty processes grew with the nodes, because their timeline reads run on the node that holds
  the agent. On the disk cluster, one step with 4 chatty processes had a 95th percentile 37% above
  the idle node's, and the step with 8 processes stayed within 1%.
- 4,096 streams to sleeping agents at the same moment all finished on three nodes on Postgres,
  and no message returned `503`. On three nodes on disk, with the SDKs' retries turned off, all
  4,096 also finished and none returned `503`. The first piece of text arrived after 72 s at the
  median and 111 s at the 95th percentile, because the nodes streamed 1,024 replies at a time and
  the other streams waited for a place. On one node on disk with retries turned off, 3,556 streams
  finished and 540 couldn't connect, because the node's queue of new connections was full.
- If an agent takes longer than 30 seconds to load, the message returns `503` with a `Retry-After`
  header. The SDKs send the message again, up to twice, after the seconds that the header names.
- The three nodes were restarted one at a time while apps sent 32 messages at once. On Postgres,
  all 13,047 replies finished, and none failed. On disk, all 12,887 replies finished, none failed,
  and no request hung. Each node took 1.5 to 1.9 seconds to stop and was ready again within
  4.1 seconds.
- On the disk cluster, `kill -9` stopped a node that held 600 awake agents. Messages sent to the
  other two nodes reached the first of those agents after 25 s, half of them within 42 s, and all
  of them within 94 s. Surviving nodes check for agents to recover every 30 seconds.
- On the disk cluster, 64 agents with conversations of 200 messages each received messages back to
  back for 120 s, and each agent was moved to another node every 2 seconds. 3,781 moves finished
  and 5 failed. A move took 13 ms at the median and 22 ms at the 95th percentile. No agent's state
  was unreadable after the run. On main at commit `1beb0e0d`, before the store read an agent's
  state consistently, the same run finished 1,515 moves, and 525 failed with `503`.
- After the runs, each node's copy of the store took 5.5 GB on disk. One node with the same
  sleeping agents and the 4,096 agents with short conversations took 1.4 GB.
- With the default 10 connections to Postgres, three nodes answered 384 replies a second with 256
  messages at once, and the 95th percentile was 0.90 s. With 40 connections, they answered 444,
  and the 95th percentile was 0.76 s. With 128 messages at once or fewer, both settings answered
  the same. On a cluster, raise `pool_size` in the [storage URL](/run/storage/), and keep the total
  across nodes below the database's `max_connections`.
- Tool workers ran on the same three Postgres nodes. A tool turn took 22 to 24 ms of the nodes'
  CPU with 1, 1,000 or 10,000 workers connected, and the nodes answered 259 to 273 tool turns a
  second with 64 at once. Each simulated worker took 200 ms to answer a call.

### Clusters on Fly.io

The same image ran on Fly.io `performance-4x` machines with 16 GB, in the `iad` region, with the
disk store on a Fly volume on each machine. The load generator and the test model server ran on
one more machine of the same size in the same region. Each step ran for 30 seconds.

| | 1 node | 3 nodes | 6 nodes |
| --- | --- | --- | --- |
| Replies a second, 128 at once: rate, median, 95th percentile | 75, 1.71 s, 2.45 s | 86, 0.80 s, 1.55 s | 92, 0.68 s, 1.65 s |
| Most replies a second | 77 | 110 | 154 |
| What ran out first | node CPU | one node's CPU | not measured |

- One node used 92% of its CPU at every step from 64 to 1,024 messages at once.
- On 3 and 6 nodes, 30 to 81 messages timed out after 30 s in each step with 64 or 128 messages
  at once. The steps with more messages at once had at most one timeout.
- While the 3 node cluster defined agents and gave their conversations messages, the store grew
  to 30 GB on each node within minutes, and the same data took 5.5 GB on the NVMe host. The
  store's write-ahead log grew to about 4 GB for each part of the store, because the volume
  couldn't write it back into the database as fast as it grew. Two earlier runs with 20 GB volumes
  filled their volumes and stopped. Daemon 0.1.48 limits each log: the store starts a log again when
  it is larger than 64 MB. This run came before that change and wasn't repeated on Fly.io. Give each
  node of a disk cluster a fast disk with room for several times its data.
- On 6 nodes, 64 agents were moved every 2 seconds while they received messages. 3,270 moves
  finished and 21 failed. A move took 208 ms at the median and 486 ms at the 95th percentile. No
  agent's state was unreadable after the run.
- On 6 nodes, a machine that held 496 awake agents was killed. Messages sent to the other nodes
  reached the first of those agents after 6 s, half of them within 12 s, 95% within 19 s, and all
  of them within 52 s.

### A large Postgres table

This test measured Postgres alone, on the host from [One node](#one-node). It replayed the SQL
statements that daemon 0.1.55 runs for a reply that calls no tools, for conversations chosen at
random. No daemon ran, so the test shows what the table can do and not how many replies a deployment
of that size serves. Postgres 17.12 was limited to 4 CPUs and 16 GB, with its data on an NVMe drive.
Autovacuum was off, so the test doesn't show the cost of cleaning up old rows. Each run lasted 25
seconds, after 5 to 15 seconds of the same load.

| | 100 million events, 1 million conversations | 400 million events, 4 million conversations |
| --- | --- | --- |
| Table and its primary key | 76 GB and 12 GB | 317 GB and 47 GB |
| Replies a second, 32 at once, two runs | 1,751 and 1,607 | 1,442 and 1,063 |
| 95th percentile of the database's time for a reply | 68 ms | 68 ms and 121 ms |
| Replies a second, 128 at once | 1,147 | 955 |

- **Agents to start again:** every 30 seconds, each node lists the agents that aren't asleep, to find
  those of a node that died. With 4 million saved agents, 283,000 of them awake, the list took 8.4
  seconds just after Postgres started and 0.17 seconds after that. An
  [index](/run/storage/#in-postgres) holds only the agents that aren't asleep. Postgres built the
  index in 292 seconds.
- **Retention:** a check of 500,000 conversations with nothing to delete took 129 seconds. At that
  rate, 4 million conversations take about 17 minutes. The daemon checks every hour. Deleting events
  takes more time.
- **Partitions:** with 100 million events, 32 hash partitions on the key served 273 and 318 replies a
  second, 32 at once. A reply reads events by a range of keys, so Postgres has to look in every
  partition.
- The list of agents ran the SQL statement of commit `4dd68685`, which is newer than daemon 0.1.56.
  Daemon 0.1.56 and earlier releases list every saved agent, which took 255 to 322 seconds with 4
  million. The retention check ran the code of daemon 0.1.56. Earlier releases need about 4.7 hours
  for 4 million conversations.

### How to repeat this

1. Run Postgres 17 on a drive that no other database uses, and a test model server that answers
   OpenAI chat requests after a fixed delay, streams a fixed number of pieces, or asks for a given
   number of tool calls.
2. Start the daemon with its endpoints pointing at the test server, `idle_timeout: 60`, and
   `max_per_provider: 1024`. For the disk columns, leave `storage:` out of `config.yaml`, so that
   each node uses the disk store.
3. Define agents through the HTTP API, and give each conversation its messages before the run.
4. Drive the load with a program that uses an SDK in forked processes, with one thread for each
   person. Record each reply's time from the message to the finished reply, and each read's time.
5. Read the node's memory and CPU from its control group once a second: `memory.current`,
   `memory.stat` and `cpu.stat`.
6. Raise the load in steps of 60 seconds, and stop when the 95th percentile grows past 25% of its
   value on an idle node. Repeat a step when the host is busy with other work.

## Grow

1. Watch memory and CPU on the dashboard's [Nodes](/run/dashboard/) page.
2. If replies are slow and the node's CPU is busy, use a machine with more CPUs, or read
   timelines a page at a time.
3. If replies are slow while the CPU has room, your agents wait on `max_per_provider`. Raise it if
   your provider allows more calls at once, and leave memory for the calls that stream.
4. If replies are slow on a cluster and Postgres's CPU is busy, give Postgres more CPUs before you
   add nodes.
5. If memory is nearly full, use a larger machine or shorten `idle_timeout`.
6. For more agents than one machine runs, or to keep agents running when a machine fails,
   [run a cluster](/run/cluster/).
