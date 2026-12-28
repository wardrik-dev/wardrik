---
title: Run on Kubernetes
description: "Run a cluster of Wardrik nodes on Kubernetes with the Helm chart, with the store in Postgres, and upgrade it without stopping agents."
sidebar:
  order: 2.5
---

The Helm chart runs Wardrik on Kubernetes. With more than one replica, the nodes run as one
[cluster](/run/cluster/): any node answers the HTTP API, and when a node stops, the other nodes
restart its agents. This page sets up a three-node cluster that keeps its store in Postgres, which
is the setup to use in production.

You need:

- Kubernetes 1.30 or later, and Helm 3 or later.
- A Postgres database that the cluster's pods can reach, such as a managed database in the same
  private network. Wardrik creates its one table on startup.
- An API key for a model provider, such as an Anthropic key.

## 1. Create the Secret

The chart reads environment variables from a Secret that you create. Every node of a cluster must
share the vault key and the Erlang cookie, so put both in the Secret:

```sh
kubectl create secret generic wardrik \
  --from-literal=WARDRIK_PASSWORD="$(openssl rand -hex 24)" \
  --from-literal=WARDRIK_VAULT_KEY="$(openssl rand -base64 32)" \
  --from-literal=RELEASE_COOKIE="$(openssl rand -hex 32)" \
  --from-literal=DATABASE_URL=postgres://wardrik:PASSWORD@db.internal:5432/wardrik \
  --from-literal=ANTHROPIC_API_KEY=sk-ant-...
```

- `WARDRIK_PASSWORD` is the admin's password. Apps use it in `WARDRIK_URL`.
- `WARDRIK_VAULT_KEY` encrypts the vault's secrets in the store. Keep a copy of it outside the
  cluster. Without it, you can't decrypt the secrets in a backup. See [the vault](/build/vault/#the-vault-key).
- `RELEASE_COOKIE` lets the nodes connect to each other. Anyone who has the cookie and can reach a
  node can run code on that node.
- `DATABASE_URL` is the Postgres connection URL. Add `?ssl=true` to connect over TLS.

## 2. Install the chart

Write the chart's values to a file. `config` is the contents of
[`config.yaml`](/reference/config/), and `${DATABASE_URL}` in it reads the Secret's variable:

```yaml title="values.yaml"
replicas: 3
config:
  http:
    ip: 0.0.0.0
  storage:
    postgres:
      url: ${DATABASE_URL}
resources:
  requests:
    cpu: "1"
    memory: 1Gi
  limits:
    memory: 2Gi
```

Install the chart, and wait for the three nodes to be ready:

```sh
helm install wardrik oci://ghcr.io/wardrik-dev/charts/wardrik -f values.yaml
kubectl rollout status statefulset/wardrik
kubectl exec wardrik-0 -- wardrik status
```

```text
The deployment runs at http://127.0.0.1:4747.
NODE                 AGENTS
wardrik@10.244.0.12  0
wardrik@10.244.0.13  0
wardrik@10.244.0.14  0
0 asleep
```

In the same namespace, apps connect to `http://admin:PASSWORD@wardrik:4747`. The Service sends
each request to any ready node. See [Connect your app](/getting-started/connect-your-app/).

With more than one replica, the chart does the following for you:

- It sets `cluster.dns` and `cluster.size` in `config.yaml`. Each node finds the others at the
  addresses of a headless Service named `RELEASE-nodes`.
- It names each node `wardrik@` followed by the pod's address, and makes Erlang distribution listen
  on that address.
- It starts the nodes together, and replaces them one at a time when you upgrade.
- It adds a PodDisruptionBudget, so that a node drain stops one node at a time.
- It asks Kubernetes to run the nodes on different Kubernetes nodes, when it can. Set `affinity`
  to replace this.

## Memory limits

Set `resources.limits.memory` on every pod. Kubernetes stops a pod that uses more memory than its
limit, without warning, however much memory the Kubernetes node has free.

- The daemon reads the pod's limit from its control group, under cgroup v2 or cgroup v1. The
  dashboard's Nodes page and the `deployment.runtime` operation show the memory each pod uses
  against its limit. A pod without a limit shows the Kubernetes node's memory.
- You can't rely on `agents.max_memory` to keep a pod under its limit, because `max_memory`
  measures the memory of the whole Kubernetes node. Set `agents.max_per_node` to the number of
  agents and conversations that fit in the limit instead. [Size a machine](/run/size-a-machine/)
  says how much memory an agent uses.

```yaml title="values.yaml"
config:
  agents:
    max_per_node: 500
```

## 3. Add agent files and policies

Agent files, policies and workflows go in `files`, by their path in the config directory. Every
node reads the same files:

```yaml title="values.yaml"
files:
  agents/triage.md: |
    ---
    model: anthropic:claude-haiku-4-5
    ---
    Sort incoming support requests by how urgent they are.
  policies/careful.yaml: |
    ask: ["*"]
```

Run `helm upgrade` after you change `files`. The chart replaces the nodes one at a time, and each
node reads the new files when it starts.

Agents, policies and workflows that people save while the daemon runs are in the store, so every
node sees them without a file.

## Scale the cluster

Change `replicas` in your values file, and run `helm upgrade`:

```sh
helm upgrade wardrik oci://ghcr.io/wardrik-dev/charts/wardrik -f values.yaml
```

Change the number of nodes with `helm upgrade`, not with `kubectl scale`, because the chart writes
the number into `cluster.size`.

New agents start on the node with the most capacity. Agents that already run stay on their node.
[Spread agents](/run/cluster/#spread-agents) describes the limits that decide where agents run.

## Upgrade

Set the new version in `image.tag`, or upgrade the chart, and run `helm upgrade`. Read the
[changelog](https://github.com/wardrik-dev/wardrik/blob/main/packages/wardrik_daemon/CHANGELOG.md)
for lines that start with **Breaking:** first. [Upgrade and back up](/run/upgrade-and-back-up/)
describes the steps.

During the upgrade, Kubernetes replaces one node at a time and waits for the new node to be
ready:

- A stopping node keeps answering for `preStopSeconds`, 5 by default, so that the Service stops
  sending it requests before it stops.
- The agents of a stopping node start again on another node, or on the new node. Their
  conversations, files and pending approvals stay in the store.
- A turn that was running on the stopping node continues where it stopped, and doesn't repeat
  tool calls that finished.

## Back up

Keep two things, because each is useless without the other:

- **The database.** Use your Postgres host's snapshots or point-in-time recovery. To copy the
  store to a file, run `kubectl exec wardrik-0 -- wardrik dump /data/wardrik.dump`, then
  `kubectl cp wardrik-0:/data/wardrik.dump wardrik.dump`. Delete the file from the pod afterwards.
- **The vault key.** Keep `WARDRIK_VAULT_KEY` outside the cluster, such as in your secrets manager.

[Move to another store](/run/storage/#move-to-another-store) describes how to restore a dump.

## Watch the cluster

- Kubernetes checks each node at `/ready` and `/health`. A node is ready once it can serve
  requests.
- To send traces and logs to an OpenTelemetry backend, add the variables to `env`:

  ```yaml title="values.yaml"
  env:
    - name: OTEL_EXPORTER_OTLP_ENDPOINT
      value: http://otel-collector.observability:4318
    - name: OTEL_SERVICE_NAME
      value: wardrik-production
  ```

  See [Export telemetry](/run/opentelemetry/).
- `kubectl logs wardrik-0` shows one node's log.

## Keep data in your network

With the store in your own Postgres, Wardrik keeps conversations, files and secrets inside your
network. Data leaves the cluster only for the services that you connect, such as model providers.
[Security and data handling](/run/security/) lists what each service receives, how long the
daemon keeps data, and how to delete it.

Nodes talk to each other over Erlang distribution, which isn't encrypted. Run the cluster on a
network that you trust, and use a NetworkPolicy so that only the nodes reach each other's ports.

## Let agents run computers in the cluster

With `rbac.computers: true`, the chart gives the daemon's ServiceAccount the right to start pods,
run commands in them and delete them, in the release's namespace or in `rbac.computersNamespace`.
The Kubernetes computer adapter uses these rights to run agents' computers and workflow runners as
pods.

## Size the nodes

[Size a machine](/run/size-a-machine/) describes how much memory and CPU agents need, and the
limits that keep a node from running more agents than it can.

These numbers were measured with three nodes on kind v0.33, on one Kubernetes node on a 32-core
Linux machine with 94 GB of memory, with the store in Postgres 17 in the same cluster:

| What was measured | Result |
| --- | --- |
| A running agent's node deleted with `kubectl delete pod` | the agent ran again 12 s later |
| A running agent's node killed with `--grace-period=0 --force` | the agent ran again on another node 8 s later |
| `helm upgrade` that replaced all three nodes | 34 s, and none of 231 API requests sent during it failed |

## Settings

| Value | Default | Description |
| --- | --- | --- |
| `replicas` | `1` | the number of nodes |
| `existingSecret` | `wardrik` | the Secret whose keys become environment variables |
| `config` | `http.ip: 0.0.0.0` | the contents of `config.yaml` |
| `files` | `{}` | agent files, policies and workflows, by their path in the config directory |
| `env`, `envFrom` | `[]` | more environment variables, and more sources of them |
| `persistence.enabled` | `true` | a volume for each node's data. With the store in Postgres, and the vault key and cookie in the Secret, the volume holds nothing that must last |
| `persistence.size`, `persistence.storageClass` | `10Gi`, the default class | the volume's size and storage class |
| `service.type`, `service.port` | `ClusterIP`, `4747` | the Service that apps connect to |
| `podDisruptionBudget.maxUnavailable` | `1` | the most nodes that a node drain stops at once |
| `serviceAccount.create`, `serviceAccount.name` | `true`, the release's name | the pods' ServiceAccount |
| `rbac.computers`, `rbac.computersNamespace` | `false`, the release's namespace | rights for the Kubernetes computer adapter |
| `resources` | 250m CPU, 512Mi memory requested | each node's resources |
| `preStopSeconds` | `5` | how long a stopping node keeps answering |
| `terminationGracePeriodSeconds` | `60` | how long Kubernetes waits for a node to stop |
| `podAnnotations`, `nodeSelector`, `tolerations`, `affinity` | none | where and how pods run |
