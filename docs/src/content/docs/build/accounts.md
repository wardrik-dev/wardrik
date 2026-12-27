---
title: Connect accounts
description: "Each user connects their own accounts with OAuth, so their agents call MCP servers with their credentials."
sidebar:
  order: 2
---

Connect each user’s account so agents can call MCP tools with that user’s credentials.
Define an OAuth provider, then reference it in the MCP server’s `credential` setting:

```yaml title="~/.config/wardrik/config.yaml"
base_url: https://agents.example.com

oauth:
  providers:
    github:
      issuer: https://github.com/login/oauth
      resource: https://api.githubcopilot.com/mcp/
      client_id: ${GITHUB_CLIENT_ID}
      client_secret: ${GITHUB_CLIENT_SECRET}
      scopes: [repo]
      flow: device

mcp:
  github:
    url: https://api.githubcopilot.com/mcp/
    credential: github
```

Restart the daemon, then connect your account:

```sh
wardrik connection connect github
```

```text
Sign in to github at https://github.com/login/device with the code BCDF-GHJK
Connected github.
```

- An agent calls the server with its owner's account.
- `flow: device` prints a code to enter at the provider. The command exits when the sign-in is
  granted, declined or expired.
- Without `flow: device`, the command prints a link. Sign in, then enter the code the page shows, or run
  `wardrik connection pair github CODE`.
- Pairing codes are single-use, expire after 10 minutes, and belong to the user who started the sign-in.

## Your accounts

```sh
wardrik connection ls                    # available providers, and your connections
wardrik connection disconnect github     # delete it; the next call prompts again
```

Commands use the identity associated with your token. Users can manage only their own account connections.

## Calls before connecting

If an agent calls the server before its owner connects, the call pauses. The sign-in link is never
added to the conversation or a notice. Get it from:

- the notice's **Show link** button in Slack, visible only to the user who clicks it;
- `GET /v1/agents/{agent}/interrupts/{interrupt}/authorization`, as `{"url": ..., "code": ...}`.

Once the account is connected, the call resumes.

## OAuth apps added at runtime

An org or user can add their own OAuth app while the daemon runs:

```sh
echo "$LINEAR_SECRET" | wardrik vault put LINEAR_SECRET --org acme --for client_secret
wardrik provider save linear --org acme \
  --issuer https://linear.app --client-id abc123 --secret LINEAR_SECRET --scope read
wardrik provider ls --org acme
```

When multiple OAuth apps have the same provider name, Wardrik uses the user’s app first, then
the organization’s, then the app in `config.yaml`.

## Over HTTP

```sh
curl -s -H "authorization: Bearer $TOKEN" http://127.0.0.1:4747/v1/connections
# {"connections": [{"provider": "github", "connected": false, "signing_in": false}]}

curl -s -X POST -H "authorization: Bearer $TOKEN" http://127.0.0.1:4747/v1/connections/github
# {"provider": "github", "connected": false, "authorization": {"url": "https://…", "code": "BCDF-GHJK"}}
```

- `signing_in` is `true` while a sign-in you started is in progress.
- `POST /v1/connections/{provider}/pair` completes a browser sign-in with its code.
- `DELETE /v1/connections/{provider}` deletes the connection.
- Apps added at runtime are at `/v1/owners/{owner}/providers`. See the
  [HTTP API reference](/reference/http-api/).

## A credential broker

A broker is your app's endpoint for credentials and [app rules](/build/app-rules/#over-http). It
gives credentials in place of the vault. Use one to keep
tokens in your own secret manager, to issue short-lived tokens, or to connect accounts through
another service.

```yaml title="~/.config/wardrik/config.yaml"
broker:
  url: https://broker.internal/credentials
  secret: ${BROKER_SECRET}
  credentials: [gmail]

mcp:
  gmail:
    url: https://mail.example.com/mcp
    credential: gmail
```

When a call needs `gmail`, the daemon posts a signed request to `url`:

```json
{"type": "credential", "credential": "gmail", "principal": "acme/@maria",
 "agent": "acme/@maria/inbox", "call": "call_1", "refused": false}
```

`principal` names who the call acts for:

1. When a person sent the latest message the agent is answering, `principal` is that person. For
   example, when Maria asks `inbox` something through chat or the HTTP API, `principal` is
   `acme/@maria`, even if the agent belongs to the deployment or an org.
2. Otherwise, `principal` is the agent's owner. This covers scheduled runs, webhooks, notices,
   and answers from agents that the agent delegated to.

A broker can use `principal` to give each person their own account. If the agent has no owner
and no person sent the message, the daemon doesn't ask the broker, and the call fails.

The broker answers `200` with one of:

| Answer | What happens |
| --- | --- |
| `{"token": "...", "expires_in": 3600}` | The call goes ahead. The daemon keeps the token in memory for each agent until it expires. |
| `{"url": "https://...", "headers": {...}, "expires_in": 3600}` | The same, and the MCP server is reached at that URL with those headers. Either may come alone or with `token`. |
| `{"authorize": "https://..."}` | The call pauses until the user signs in at that link, as for an OAuth sign-in. |
| `{"error": "..."}` | The call fails with that message. |

When a credential changes, the broker posts a signed request to
[`/v1/broker`](/reference/http-api/#tell-wardrik-about-a-change-from-the-broker):

- `{"type": "granted", "credential": "gmail", "principal": "acme/@maria"}` resumes the calls
  that wait for that credential.
- `{"type": "revoked", ...}` makes the daemon forget the token and close MCP connections that use it.

While a call waits on an `authorize` link, the daemon asks the broker again every 30 seconds with
the same request. When the broker answers a token or an error, the call carries on. A broker that
can't reach the daemon, such as one on another network, can leave out `granted`. The daemon
stops asking when `approval_timeout` has passed.

### Servers the broker lists

A broker can also list the MCP servers that it gives credentials for. Then `config.yaml` needs no
`mcp` entry for each account, and a new account works within minutes, with nothing to restart.

The daemon asks when it starts, with a signed request whose body is `{"type": "servers"}`. The
broker answers `200` with each server by name:

```json
{"servers": {"gmail_work": {"credential": "gmail_work", "url": "https://broker.internal/mcp", "trusted": false}},
 "expires_in": 300}
```

- Each server needs `credential`. Leave out `url` when the broker gives the URL with each
  credential. `trusted` is `false` unless set.
- The daemon saves each server as one of the deployment's servers, as the admin. A server that is
  saved again keeps the `gated` and `except` names it has, which a pack may have added.
- The daemon removes a deployment server that signs in with a credential the broker answers, when
  the broker no longer lists it.
- The daemon leaves alone a server that `config.yaml` declares, or that was saved with another
  sign-in, and logs why.
- The daemon asks again after `expires_in` seconds, which is 300 unless set. If the broker answers
  an error, or no `servers`, nothing changes. A broker that doesn't list servers can answer
  `{"error": "..."}`.

Notes:

- Requests are signed in both directions with `secret`, as
  [Standard Webhooks](https://www.standardwebhooks.com/) specifies. Check `webhook-signature`
  on each request the daemon sends.
- `refused` is `true` after a service refused the last token the broker gave.
- Without `expires_in`, the daemon asks the broker on every call.
- The broker can answer each agent differently, because the daemon keeps a token per agent.
- An MCP server whose broker always gives a URL leaves out `url`, as below. Each user then
  reaches it at their own URL, such as a tenant's endpoint or a proxy that adds the real
  credential on the way out.
- Headers from the broker replace the server's own headers of the same name.
- `wardrik doctor` checks that the broker answers.

```yaml title="~/.config/wardrik/config.yaml"
mcp:
  gmail:
    credential: gmail
```

### Add a server that uses the broker

You can also add servers while the daemon runs. In `credentials`, use a glob to cover the
credentials you add later:

```yaml title="~/.config/wardrik/config.yaml"
broker:
  url: https://broker.internal/credentials
  secret: ${BROKER_SECRET}
  credentials: [team-*]
```

Then name the credential when you save the server:

```sh
wardrik server save notion --url https://mcp.notion.com/mcp --broker team-notion --org acme
```

- The server receives the credential of each user whose agent calls it. Only add servers you trust
  with it.
- A glob also covers OAuth providers and secrets whose names match. The broker then gives those
  credentials too, so use a prefix that only the broker's credentials have.

### Link to a broker

Some brokers let you link the deployment from the command line instead of writing `broker` by
hand. Run `wardrik broker connect` with the broker's link URL:

```sh
wardrik broker connect https://broker.example.com/link
```

1. The command shows a link and a code. If the machine has a browser, the command opens the link.
2. Open the link, sign in to the broker, and check that the page shows the same code. Then approve
   the deployment.
3. The broker gives the deployment its settings. The command seals the broker's secret in the vault
   as `BROKER_SECRET`, writes `broker` in `config.yaml`, and restarts the daemon.

The broker lists the deployment by the machine's name. To use another name, give `--name NAME`.
If `config.yaml` already has a broker, the command asks before it replaces it. `--yes` replaces it
without asking.

A broker serves the link at one URL, in these steps:

1. The command posts `{"name": "laptop"}`. The broker answers `200` with a `device_code`, a
   `user_code`, a `verification_uri`, the seconds until the link expires as `expires_in`, and the
   seconds to wait between polls as `interval`. The broker may also give a
   `verification_uri_complete`, a link that carries the user code. The command opens that link if
   the broker gives it.
2. Every `interval` seconds, the command posts `{"device_code": "..."}`. Until the person approves,
   the broker answers `400` with an `error`:
   - `authorization_pending` means that the person hasn't approved yet.
   - `slow_down` asks the command to wait 5 more seconds between polls.
   - `access_denied` means that the person refused the link. The command stops and changes nothing.
   - `expired_token` means that the link expired. The command stops and changes nothing.
3. Once the person approves, the broker answers `200` with the settings that `config.yaml`'s
   `broker` takes:

   ```json
   {"broker": {"url": "https://broker.example.com/credentials", "secret": "whsec_...",
    "credentials": ["team-*"]}}
   ```

## Details

- Browser sign-ins redirect to `{base_url}/oauth/callback`. Register that URL with the provider.
  See [Public HTTPS access](/run/public-address/).
- A provider needs an `issuer`, a `resource`, or both `authorization_endpoint` and
  `token_endpoint`. See all settings in [`config.yaml` › oauth](/reference/config/#oauth).
- Without a `client_id`, the daemon registers a client with the provider on the first sign-in.
- An HTTP server receives the token as `authorization: Bearer <token>`. A command server receives
  it in the environment variable named by `credential_env`.
- Tokens are refreshed on expiry. If a refresh fails, the user is prompted to connect again.
- Connections are stored in the [vault](/build/vault/).
