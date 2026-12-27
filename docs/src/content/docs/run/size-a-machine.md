---
title: Size a machine
description: "Choose a machine for the agents you run, and set how many each node takes."
sidebar:
  order: 1.5
---

Agents spend most of their time waiting for models, so a small machine runs many of them. Memory
sets how many agents a node keeps running. CPU sets how quickly many of them answer at once.

[Wardrik Cloud](https://cloud.wardrik.tech) runs the machine for you.

## Choose a size

Start with the row that matches your busiest moment.

| Machine | Good for |
| --- | --- |
| 1 shared CPU, 1 GB | a person or a small team; up to 50 agents answering at once |
| 4 shared CPUs, 2 GB | a team; up to 200 agents answering at once |
| 1 full CPU, 1 GB | steady traffic; up to 500 agents answering at once |
| 1 full CPU, 2 GB | a product with many users; 1,000 agents answering at once |
| [A cluster](/run/cluster/) | more agents, or agents that keep running when a machine fails |

- A node stops waking agents when 85% of the machine's memory is in use. Memory the system can
  reclaim, such as its file cache, counts as free. The node keeps running the agents it has, and
  a message to a sleeping agent returns `503` until memory frees up. To change the limit, set
  `max_memory`.
- In a container or a Kubernetes pod with a memory limit, `max_memory` still measures the memory
  of the whole machine, not the limit. Set `max_per_node` there, so that the container stays under
  its limit.
- An agent that stays idle for [`idle_timeout`](/reference/config/), 15 minutes unless set, goes to
  sleep. A sleeping agent uses no memory and wakes when something asks it. You can have many more
  agents than a machine keeps awake.
- `max_per_node` limits the number of agents and conversations a node runs, whether they're busy
  or idle. It has no default.
- A shared CPU gives each machine a small part of a CPU all the time, and a full one for short
  bursts. That suits agents that answer a few people at a time.

```yaml title="~/.config/wardrik/config.yaml"
agents:
  max_memory: 85
```

## Estimate memory

Plan for 300 MB for Wardrik. Then add the memory of the agents that are awake and of the turns
that are waiting for a model.

| What | Memory |
| --- | --- |
| A sleeping agent | a few KB, for its record and its triggers' timers |
| An awake agent with a short conversation | 0.1 MB |
| An awake agent with a long conversation | up to 0.5 MB |
| A turn waiting for its model | 2 to 3 MB |

- An agent's conversation stops growing in memory when [compaction](/reference/agent-files/#compaction)
  summarises it. Compaction runs when the conversation reaches half of the model's context window.
  A conversation just below that point is the longest that an awake agent holds.
- A node makes up to 64 calls to one provider at the same time. Turns that wait for a call to
  start use little memory.
- For example, 1,000 awake agents with long conversations and 64 turns waiting for a model need
  about 300 MB + 500 MB + 200 MB, or 1 GB.
- Leave room for the programs your agents start, such as MCP servers. They can use more memory
  than the agents do.
- To lower memory use, shorten `idle_timeout`.

## Estimate CPU

A reply takes 10 to 20 ms of CPU. The rest of the time, the agent waits for its model.

A node makes up to 64 calls to one provider at the same time, and the others wait their turn. This is
why the times below grow with the number of agents, even when the CPU has room. Agents that use
several providers wait less. If your provider allows more calls at once, raise
[`max_per_provider`](/run/model-gateway/#settings), up to 1024. Each turn that waits for its model
then holds its 2 to 3 MB, so leave memory for them.

## What we measured

Every agent got a message at the same moment, which is harder than a normal day. The model was a
test server that took 4 seconds to answer. The times are from the message to the finished reply.

| Machine | Agents | Half replied within | 95% replied within | Memory |
| --- | --- | --- | --- | --- |
| 1 shared CPU, 1 GB | 50 | 6 s | 7 s | 331 MB |
| 4 shared CPUs, 2 GB | 50 | 5 s | 5 s | 430 MB |
| 4 shared CPUs, 2 GB | 200 | 10 s | 16 s | 378 MB |
| 1 full CPU, 1 GB | 50 | 4 s | 4 s | 364 MB |
| 1 full CPU, 1 GB | 200 | 9 s | 13 s | 356 MB |
| 1 full CPU, 1 GB | 500 | 17 s | 33 s | 496 MB |
| 1 full CPU, 2 GB | 1,000 | 34 s | 62 s | 703 MB |

- The shared CPUs ran at 6.25% of a CPU each, without bursts. Hosts differ in how much of a CPU they
  give a shared one.
- With conversations of about 8,000 words, 500 agents on the full CPU with 1 GB used 646 MB, and half
  replied within 18 s.

## Many agents on one machine

One node held 100,000 agents, each with its own conversation and a weekly trigger, on Postgres. The
machine was a 32-thread AMD Ryzen AI Max+ 395 with 94 GB of memory, running daemon 0.1.40 and
Postgres 17 side by side. `idle_timeout` was 60 seconds, so agents fell asleep a minute after they
answered.

| What | Measured |
| --- | --- |
| Making agents through `POST /v1/owners/{owner}/agents`, 64 at a time | 220 to 245 a second, from 30,000 to 100,000 agents |
| Memory with 92,000 agents asleep | 634 MB in all |
| Time from start to ready with 92,000 agents asleep | 1.2 s |
| Size of the Postgres database | 1.1 GB |

Then a burst of sleeping agents got a message at the same moment. Each one woke, read its
conversation from Postgres, and answered. The model was a test server.

| Agents woken | Model's answer took | `max_per_provider` | Half replied within | 95% replied within | Peak memory |
| --- | --- | --- | --- | --- | --- |
| 1,000 | 4 s | 64, the default | 33 s | 61 s | 1.3 GB |
| 2,000 | 4 s | 64, the default | 65 s | 122 s | 1.6 GB |
| 2,000 | 4 s | 1024 | 7.5 s | 11 s | 5.9 GB |
| 2,000 | 50 ms | 1024 | 4.8 s | 8.6 s | 1.4 GB |

- With the default limit, the node made 16 calls a second: 64 calls at a time, each taking 4
  seconds. The burst waited on that limit, not on the machine. The 1,000-agent row matches the same
  row on a much smaller machine above for this reason.
- With the limit raised, 2,000 agents answered about as fast as the model did. Each waiting turn held
  about 2.6 MB, so memory grew to 5.9 GB.
- With a fast model, the node woke about 230 sleeping agents a second. Waking an agent reads its
  conversation and its definition from the database, so a faster database wakes agents faster.

## Grow

1. Watch memory and CPU on the dashboard's [Nodes](/run/dashboard/) page.
2. If replies are slow and the CPU is busy, move from a shared CPU to a full one.
3. If replies are slow while the CPU has room, your agents wait on `max_per_provider`. Raise it if
   your provider allows more calls at once, and leave memory for the turns that wait.
4. If memory is nearly full, use a larger machine or shorten `idle_timeout`.
5. For more agents than one machine runs, or to keep agents running when a machine fails,
   [run a cluster](/run/cluster/).
