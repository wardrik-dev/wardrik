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
| A sleeping agent | none |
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
several providers wait less.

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

## Grow

1. Watch memory and CPU on the dashboard's [Nodes](/run/dashboard/) page.
2. If replies are slow and the CPU is busy, move from a shared CPU to a full one.
3. If memory is nearly full, use a larger machine or shorten `idle_timeout`.
4. For more agents than one machine runs, or to keep agents running when a machine fails,
   [run a cluster](/run/cluster/).
