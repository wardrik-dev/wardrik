---
title: Upgrade and back up
description: "Upgrade Wardrik, roll back a release, and back up configuration, state, and encryption keys."
sidebar:
  order: 8
---

## Upgrade

Install the release, restart the daemon, and check the running version:

```sh
curl -fsSL https://wardrik.dev/install.sh | sh
systemctl --user restart wardrik
wardrik version
```

- Without `WARDRIK_VERSION`, it installs the latest release, including pre-releases.
- The new release installs next to the old one. The running daemon continues using the previous release until restarted.
- To roll back, run the script with `WARDRIK_VERSION` set to the previous release, and restart.
- A service installed by 0.1.0-rc.23 or earlier runs the release it was installed from, not the
  newest. Run `wardrik service install` once to point it at the newest.

In Docker, start a new container with the same volumes:

```sh
docker pull ghcr.io/wardrik-dev/wardrik:0.1.0-rc.35
docker rm -f wardrik
docker run -d --name wardrik -p 127.0.0.1:4747:4747 \
  -v wardrik-config:/config -v wardrik:/data ghcr.io/wardrik-dev/wardrik:0.1.0-rc.35
```

A release reads everything an earlier one stored: each stored value carries its format's version,
and a later release upgrades it as it reads it. From 0.1.0-rc.14 on, upgrading never needs the
store emptied.

### Roles, to 0.1.0-rc.31

From 0.1.0-rc.31, `define` no longer covers setting or removing triggers. Add `trigger_set` and
`trigger_remove` to each role that grants `define` and changes triggers:

```yaml title="~/.config/wardrik/config.yaml"
roles:
  workers:
    rules:
      - {verbs: [create, define, trigger_set, trigger_remove, read, ask], kinds: [agent]}
```

See [Delegation](/build/delegation/#access) for the other verbs that change part of a definition.

### A cluster, to 0.1.0-rc.30

Nodes on 0.1.0-rc.30 can't share which agents run where with nodes on an earlier release. Stop
every node, then start them all on 0.1.0-rc.30. A single daemon upgrades as usual.

### From 0.1.0-rc.13 or earlier

0.1.0-rc.14 can't read what an earlier release stored. Empty the store before starting it:

```sh
wardrik stop
mv ~/.local/share/wardrik/store ~/.local/share/wardrik/store-rc13
```

- In Docker, remove `/data/store` from the `wardrik` volume:
  `docker run --rm -v wardrik:/data alpine rm -rf /data/store`.
- With Postgres, run `TRUNCATE wardrik_store;`. With S3, delete the objects under `prefix`.
- Agents in `agents/` start again from their files, with empty conversations. Add again what
  the store kept: secrets, including the model key `wardrik init` sealed, OAuth apps, servers,
  notify targets, connections, tokens, and agents created through the API. Agents' files and
  events start empty.

Rolling back is safe until the new release writes. A value it wrote at a later version stays as it
is, and the older release reports it as unreadable rather than reading it wrong.

After an upgrade, run `wardrik doctor`. It fails for each agent whose saved state the new release
can't read, and says why.

## Back up

| What | Where |
| --- | --- |
| Your files | `~/.config/wardrik`: `config.yaml`, `agents/`, `policies/`, `env` |
| The vault key | `~/.local/share/wardrik/vault_key`, or wherever `WARDRIK_VAULT_KEY` is stored |
| The store | `~/.local/share/wardrik/store`, the Postgres database, or the S3 bucket |

Back up the vault key separately from the store. Together they decrypt every secret.

A store on disk:

```sh
wardrik stop
tar -czf wardrik-store-$(date +%F).tar.gz -C ~/.local/share/wardrik store
wardrik start
```

To restore, stop the daemon, extract the archive, and start it. Back up Postgres with `pg_dump`, and a bucket with your provider's versioning or replication.

## Details

- The script verifies the release against its `SHA256SUMS`. It keeps the previous release and
  removes older ones.
- The daemon regenerates the cookie and the `wardrik` command's token on startup.
- If a release can't read an agent's saved state, such as one written by a later release or one
  waiting on a kind of approval its policies no longer have, the agent doesn't start. Its status is `unreadable`, with the reason as `problem`,
  and messages to it return an error. Defining it again starts it over with an empty
  conversation: `wardrik reload` does for agents in `agents/`. Its definition, files and events
  stay.
- `~/.config/wardrik` can be kept in a dotfiles repository. Exclude `env`, which contains keys.
