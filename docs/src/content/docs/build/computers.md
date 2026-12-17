---
title: Give agents computers
description: "Save a computer for your agents, give it a GitHub token, let agents share screenshots, and limit what it reaches."
sidebar:
  order: 3
---

An agent with a computer can clone a repository, run commands, start an app and check it in a
browser. Each piece of the agent's work gets a Linux computer of its own, which starts from an
image that you choose. Computers run on [Sprites](https://docs.fly.io/sprites), and you pay Sprites
for them.

## Add the Sprites token

Create an access token in an organization that has Sprites 2 with custom images, then seal it in the
[vault](/build/vault/):

```sh
wardrik vault put SPRITES_TOKEN --for api_key
```

Agents use the new token from their next call. You don't need to restart Wardrik. All computers use
this one token, whoever saved them.

## Save a computer

```sh
wardrik computer save app --image node:24-bookworm --setup "npm install -g pnpm" --cpus 4 --memory-gb 8
```

You can also save computers on the dashboard's Computers page, over the
[HTTP API](/reference/http-api/#computers), or by asking the [assistant](/build/assistant/).

Add the computer's name to the agent's `tools`:

```yaml title="~/.config/wardrik/agents/builder.md"
---
tools: [app]
---
You fix bugs. Open a pull request when the tests pass.
```

The agent gets these tools:

| Tool | Does |
| --- | --- |
| `app__run` | runs a shell command |
| `app__write` | writes a text file |
| `app__view` | shows the model an image, such as a screenshot |
| `app__serve` | starts an app that answers HTTP, and returns its URL |
| `app__delete` | deletes the computer and its files |

- When you save a computer again, agents use the new version from their next turn. A computer that
  an agent already started keeps its image and setup.
- You can't remove a computer while an agent lists it in `tools`.
- `wardrik doctor` can't see saved computers. If a file in `agents/` lists one, the check says that there
  is no such tool, but the agent works.
- A computer that an agent doesn't use for 7 days is deleted, with its files.

## Give it a GitHub token

Connect an [OAuth app](/build/accounts/) named `github`, then pass its token to the computer as an
environment variable:

```sh
wardrik computer save app --image my-registry.example.com/node-with-gh:24 \
  --setup "gh auth setup-git --hostname github.com --force" \
  --credential GH_TOKEN=github
```

Each command gets a fresh token of the person that the agent works for. To pass an API key instead,
seal it with `--for api_key` and use `--key`, as `--key NPM_TOKEN=NPM_TOKEN`. The key must belong to
the computer's owner.

An agent can read every secret that its commands get. Use narrow credentials that expire soon.

## Let agents share screenshots and videos

Say where to keep the files, and each agent with a computer also gets a tool such as `app__share`.
The tool uploads an image or video and returns a link, which the agent can put in a pull request.
**Anyone who has the link can open the file.**

To use an S3 bucket, allow public reads but not public listing. Seal an access key that can read,
write, list and delete objects in this bucket only:

```sh
wardrik vault put MEDIA_ACCESS_KEY_ID --for api_key
wardrik vault put MEDIA_SECRET_ACCESS_KEY --for api_key
```

Then choose the bucket under Computers on the dashboard's Settings page, or save it in a file with the
other [settings](/run/dashboard/#change-settings) that you want to keep:

```yaml title="settings.yaml"
media:
  bucket: acme-media
  endpoint: https://account.r2.cloudflarestorage.com
  public_url: https://media.acme.example
```

```sh
wardrik config save settings.yaml
```

- Saving the setting restarts Wardrik, which takes a few seconds. A new key works at once.
- Wardrik deletes each file after 30 days. Set `keep_days` to change that.
- To keep the bucket's key out of Wardrik, run an HTTP service that gives out upload links. Set
  `media.url` to its address and seal `MEDIA_TOKEN`. The service must answer as
  [`WardrikComputer.MediaService`](https://hexdocs.pm/wardrik_computer/WardrikComputer.MediaService.html)
  describes.
- The dashboard's Health page says whether the bucket or service accepts the key.
- A computer uploads its own files. If you limit what it reaches, also list the host that it uploads to,
  such as the host of `endpoint`.

## Limit what it reaches

A computer can reach every domain unless you list the ones it needs:

```sh
wardrik computer save app --image node:24-bookworm --network github.com --network registry.npmjs.org
```

`--setup` commands can always reach every domain.

## Choose who can use it

- A computer belongs to an org or a person. Use `--org ORG` or `--user USER` to say whose it is.
- For each name, an agent gets its owner's computer. If its owner has none, it gets one that a
  [role](/run/orgs/#roles-and-bindings) with the verb `use` on `computer` lets it use. If there is
  none, it gets the deployment's.
- Everyone can save computers for their own agents, and those use the deployment's Sprites token.

To set computers in a file instead, use [`computers` in `config.yaml`](/reference/config/#computers).
Those can't be changed while Wardrik runs.
