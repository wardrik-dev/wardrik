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

Start with the row that matches your busiest moment. The numbers come from the
[measurements](#measurements) below, where the test model answered in 0.5 seconds.

| Machine | Replies a second, with the 95th percentile under 1.1 s | Most replies a second |
| --- | --- | --- |
| 2 CPUs, 8 GB | 174 | 210 |
| 4 CPUs, 16 GB | 192 | 250 |
| 8 CPUs, 32 GB | 416 | 450 |
| [A cluster](/run/cluster/) | see [Clusters](#clusters) | |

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
| A sleeping agent | about 2.5 KB when the node starts, and up to 7 KB in a node that has run for a while |
| An awake agent with a short conversation, about 12 messages | about 0.8 MB |
| An awake agent with a long conversation, 200 messages | about 1.5 MB |
| A reply that streams to an app, with its agent awake | about 1.4 MB |

- A node that started with 75,000 sleeping agents used 500 to 530 MB. A node that made the same
  agents while it ran used up to 940 MB, because the runtime keeps memory that it has used once.
  Plan for 150,000 sleeping agents per GB.
- The figures for awake agents were measured 25 to 30 seconds after each agent answered a message.
  They include memory that the runtime had freed but not yet reused.
- An agent's conversation stops growing in memory when [compaction](/reference/agent-files/#compaction)
  summarises it. Compaction runs when the conversation reaches half of the model's context window.
- For example, 1,000 awake agents with long conversations and 200 streaming replies need about
  330 MB + 1,500 MB + 280 MB, or 2.1 GB.
- Leave room for the programs your agents start, such as MCP servers. They can use more memory
  than the agents do.
- To lower memory use, shorten `idle_timeout`.

## Estimate CPU

In the measurements, a reply took 9 to 16 ms of a desktop CPU core and about 36 ms of a cloud
machine's vCPU. Postgres used about 7 ms of CPU for each reply. The rest of the time, the agent
waits for its model.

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
tool workers that each ping every 15 seconds and no other work. The three nodes used 0.66 cores
in all with spinning and 0.22 cores without it. With no workers connected, they used 0.15 and
0.07 cores. Each figure is the nodes' CPU time over 120 seconds, read from their control groups.

If you want the shortest reply times under bursty load and don't mind the idle CPU, set
`ERL_FLAGS` when you start the daemon to turn spinning back on. Values in `ERL_FLAGS` take the
place of the daemon's own:

```sh
ERL_FLAGS="+sbwt medium +sbwtdcpu short +sbwtdio short" wardrik serve
```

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
| 12 messages, whole timeline | 771 | 22 ms |
| 12 messages, `limit=20` | 882 | 17 ms |
| 200 messages, whole timeline | 95 | 292 ms |
| 200 messages, `limit=20` | 618 | 24 ms |

## Kubernetes pods

Set `resources.limits.memory` on every pod, and set `agents.max_per_node` so that the agents fit in
that limit. You can't rely on `max_memory` in a pod, because `max_memory` measures the memory of the
whole Kubernetes node, not the pod's limit.

To choose `max_per_node`, subtract 330 MB for the daemon and the memory for streaming replies from
the pod's limit. Then divide the rest by the memory of one awake agent from
[Estimate memory](#estimate-memory). For example, a pod with a 2 GB limit, 200 streaming replies
and long conversations fits about 900 awake agents and conversations:

```yaml title="values.yaml"
config:
  agents:
    max_per_node: 900
```

[Run on Kubernetes](/run/kubernetes/#memory-limits) covers the rest of the pod's settings.

## Measurements

These figures come from main at commit `82de19a5`, which is daemon 0.1.42 and one later store
change, built from source. The model was a test server that speaks the OpenAI chat API and
answers after a fixed delay. Every agent stored its records in Postgres 17. Memory is the node
container's memory as the operating system counts it, read from its control group. CPU is the
container's CPU time from the same control group.

### One node

The host was an AMD Ryzen AI Max+ 395 with 16 cores, 32 threads and 94 GB of memory. Each node ran
in a container limited to the CPUs and memory in the table. Postgres ran in its own container,
limited to 4 CPUs and 16 GB, on the same host. The load generator ran on the same host too. The
host was otherwise lightly used, and its CPU was 5% to 38% busy during the runs.

| | 2 CPUs, 8 GB | 4 CPUs, 16 GB | 8 CPUs, 32 GB |
| --- | --- | --- | --- |
| Memory at start, with 75,000 sleeping agents | 503 MB | 529 MB | 520 MB |
| Time from start to ready, with 75,000 sleeping agents | 1.5 s | 1.4 s | 1.2 s |
| Replies a second, with the 95th percentile under 1.1 s | 174 | 192 | 416 |
| Median and 95th percentile at that rate | 0.71 s, 1.10 s | 0.60 s, 1.01 s | 0.58 s, 0.89 s |
| Most replies a second | 210 | 250 | 450 |
| Streams that finished, of 4,096 started at once | 2,080 | 4,096 | 4,096 |
| 2,000 sleeping agents woken at once, 4 s model: median, 95th percentile | 9.3 s, 14.2 s | 7.4 s, 11.3 s | 6.8 s, 10.8 s |
| Typical app processes | 8 | 24 | 32 |
| Chatty app processes | 4 | 8 | 16 |
| What ran out first | node CPU | node CPU | node CPU |

- **Replies:** apps sent messages to agents with short conversations, from 32 to 2,048 at once,
  and the model answered after 0.5 s. The time runs from the message to the finished reply.
- **Streams:** each stream received 60 pieces of text over 30 s. A node streamed up to 1,024
  replies from one provider at a time, which is the most `max_per_provider` allows, and the
  other streams waited for a place. On 2 CPUs, 2,016 of the 4,096 streams failed with "busy
  starting. Try again." because their agents took too long to wake. Retry such a message.
- **App processes:** each column shows the most app processes that the node served while the
  95th percentile of a message's reply time stayed within 25% of its time on an idle node. The
  next section defines the two kinds of process.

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
timeline a page at a time, as [Read history a page at a time](#read-history-a-page-at-a-time)
describes, serves more processes than the chatty row shows.

### Clusters

Each node was a Fly.io `performance-4x` machine with 4 dedicated vCPUs and 16 GB, in one region.
Postgres 17 ran on one machine of the same size, and the load generator and the test model ran in
the same region. Each node kept 40 connections to Postgres, with `?pool_size=40`.

| | 1 node | 3 nodes | 6 nodes |
| --- | --- | --- | --- |
| Replies a second, 128 at once: rate, median, 95th percentile | 92, 1.31 s, 2.48 s | 161, 0.75 s, 1.42 s | 158, 0.76 s, 1.35 s |
| Most replies a second | 106 | 211 | 168 |
| Typical app processes, in all | 8 | 16 | 8 |
| Typical app processes, per node | 8 | 5 | 1 |
| Chatty app processes, in all | 2 | 6 | 12 |
| Chatty app processes, per node | 2 | 2 | 2 |
| What ran out first | node CPU | node CPU | work that every node does for the whole cluster |

- One node on a cloud vCPU answered about half as many replies a second as a node with the same
  CPU count on the desktop host.
- Three nodes answered twice as many replies as one node. Six nodes answered no more than three,
  because each node also handles the events of every other node's replies. Add nodes past three
  for memory, and for agents that keep running when a machine fails, but not for more replies a
  second.
- Chatty processes grew with the nodes, because their timeline reads run on the node that holds
  the agent.
- On these machines, waking 1,024 or more sleeping agents with streams at the same moment failed
  some messages with "busy starting. Try again.", because the daemon waited only 5 seconds for
  each agent to load. The daemon now waits up to 30 seconds. On the desktop host, with 2 CPUs for
  the node, 4,096 streams to sleeping agents at the same moment finished 4 replies before this
  change and 4,070 after it. If an agent still takes longer to load, the message returns `503`
  with a `Retry-After` header. Send the message again with the same `id`.
- With the default 10 connections to Postgres, three nodes answered 37 replies a second with 64
  messages at once. With 40 connections, they answered 75. On a cluster, raise `pool_size` in the
  [storage URL](/run/storage/), and keep the total across nodes below the database's
  `max_connections`.

### How to repeat this

1. Run Postgres 17 and a test model server that answers OpenAI chat requests after a fixed delay,
   streams a fixed number of pieces, or asks for a given number of tool calls.
2. Start the daemon with its endpoints pointing at the test server, `idle_timeout: 60`, and
   `max_per_provider: 1024`.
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
4. If memory is nearly full, use a larger machine or shorten `idle_timeout`.
5. For more agents than one machine runs, or to keep agents running when a machine fails,
   [run a cluster](/run/cluster/).
