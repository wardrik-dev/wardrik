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

## Use the built-in computer

Every deployment has a computer named `linux`. Add it to an agent's `tools`, and the agent can start
most projects from scratch:

```yaml title="~/.config/wardrik/agents/builder.md"
---
tools: [linux]
---
You build small web apps. Check each page in a browser before you say it works.
```

- The computer starts from the Sprites base image: Ubuntu, and a user named `sprite` who can use
  `sudo`. The image has git, `gh`, mise, Node, Bun, Deno, Python with uv, Go, Rust, Ruby, Java,
  Erlang and Elixir, and C and C++ compilers.
- Its setup adds Postgres, Redis and Docker, which run as services, and ffmpeg, cmake, pnpm, and
  Playwright with Chromium.
- An agent installs another version of a language with mise. For example, `mise use node@24`.
- Postgres answers on `localhost` to the user `postgres` with the password `postgres`.
- Commands run in `/home/sprite/workspace`. The computer has 4 CPUs and 8 GB of memory.
- The first computer takes about two minutes to prepare. Each computer after that starts in seconds.
- To change it, save a computer or add an entry named `linux` in `config.yaml`'s
  [`computers`](/reference/config/#computers). Your `linux` replaces the built-in one.

## Save a computer

```sh
wardrik computer save app --image node:24-bookworm --setup "npm install -g pnpm" --cpus 4 --memory-gb 8
```

You can also save computers on the dashboard's Computers page, over the
[HTTP API](/reference/http-api/#computers), or by asking the [assistant](/build/assistant/).

After `wardrik computer save` saves the computer, it prepares the computer: the setup runs once,
and each computer that an agent starts afterwards starts from the result in seconds. If a setup
command fails, the command shows what it printed. Fix the `--setup`, and save the computer again.
To prepare a computer that you saved another way, run `wardrik computer prepare app`. A computer in
`config.yaml`, such as the built-in `linux`, is the deployment's: run
`wardrik computer prepare linux --org deployment`. If nobody prepares a computer, the first agent
that uses it waits while the setup runs.

On the dashboard's Computers page, **Start from** fills in the form with a computer for Node,
Python or a small Debian, which you can change before you save it. Saving the computer there also
prepares it, and each computer's **Test** button prepares it again and shows what the setup printed
when it fails.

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
- A computer that an agent doesn't use for 7 days is deleted, with its files. That includes the
  computers of an agent that was removed, and those started from a computer that was removed.

## Start from a devcontainer.json

If a repository has a `devcontainer.json`, save a computer from it:

```sh
wardrik computer save app --devcontainer .devcontainer/devcontainer.json
```

The computer starts from the file's `image`, and the file's `postCreateCommand` runs as the first
setup command. `--image` replaces the file's image, and each `--setup` runs after the
`postCreateCommand`. You can't use a `devcontainer.json` that builds its image from a Dockerfile or
a Compose file: push the image to a registry, and name it in the file's `image`. Features and the
file's other keys aren't used, so install those tools with `--setup`.

Setup runs before any repository is in the computer. A `postCreateCommand` that needs the
repository's files, such as `npm install`, fails there: leave it out of the file you save from, and
tell the agent to run it after it clones the repository. The assistant reads a repository's
`devcontainer.json` the same way when it saves a computer for you.

## Give it a GitHub token

Connect an [OAuth app](/build/accounts/) named `github`, then pass its token to the computer as an
environment variable:

```sh
wardrik computer save app --image my-registry.example.com/node-with-gh:24 \
  --setup "gh auth setup-git --hostname github.com --force" \
  --credential GH_TOKEN=github
```

Setup runs once for the computer, before any person's token exists, so it gets no credential.
`--force` lets `gh` set up git without a token. Older versions of `gh`, such as Debian 12's, don't
have `--force`. With those, tell git to read the token itself when a command runs:

```sh
wardrik computer save app --image debian:bookworm-slim \
  --setup "apt-get update -qq && apt-get install -y -qq git gh ca-certificates && git config --system credential.https://github.com.helper '!f() { echo username=x-access-token; echo \"password=\$GH_TOKEN\"; }; f'" \
  --credential GH_TOKEN=github
```

Each command gets a fresh token of the person that the agent works for. To pass an API key instead,
seal it with `--for api_key` and use `--key`, as `--key NPM_TOKEN=NPM_TOKEN`. The key must belong to
the computer's owner.

An agent can read every secret that its commands get. Use narrow credentials that expire soon.

## Use an image from a private registry

Name the registry in `config.yaml`, with the deployment's secret that holds its login:

```yaml
sprites:
  registries: {ghcr.io: GHCR_LOGIN}
```

Seal the login as `USER:TOKEN`, such as a GitHub user name and a token that can read packages:

```sh
wardrik vault put GHCR_LOGIN --for api_key
```

Each computer whose image comes from `ghcr.io` then pulls with that login, such as
`--image ghcr.io/acme/app:1`. Docker Hub's host is `docker.io`. A new login works at once, but you
can't add a registry while Wardrik runs, because `sprites` is read from `config.yaml` when Wardrik
starts.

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
- To keep the bucket's key out of Wardrik, [run your own upload service](#run-your-own-upload-service).
- The dashboard's Health page says whether the bucket or service accepts the key.
- A computer uploads its own files. If you limit what it reaches, also list the host that it uploads to,
  such as the host of `endpoint`.

### Run your own upload service

Instead of a bucket, `media` can name an HTTP service of yours. The service decides where each file
goes, and it alone holds the bucket's key. This one gives out upload links to an S3 bucket:

```sh
npm install @aws-sdk/client-s3 @aws-sdk/s3-request-presigner
```

```ts title="media.mts"
import { randomUUID, timingSafeEqual } from "node:crypto";
import { createServer } from "node:http";
import { json } from "node:stream/consumers";
import { PutObjectCommand, S3Client } from "@aws-sdk/client-s3";
import { getSignedUrl } from "@aws-sdk/s3-request-presigner";

type File = { name: string; type: string; bytes: number };

const { MEDIA_TOKEN, BUCKET, PUBLIC_URL, S3_ENDPOINT } = process.env;
if (!MEDIA_TOKEN) throw new Error("Set MEDIA_TOKEN.");

const s3 = new S3Client({ endpoint: S3_ENDPOINT, region: "auto", forcePathStyle: true });
const expected = Buffer.from(`Bearer ${MEDIA_TOKEN}`);

function isAllowed(header = "") {
  const given = Buffer.from(header);
  return given.length === expected.length && timingSafeEqual(given, expected);
}

async function createUpload({ name, type, bytes }: File) {
  const key = `${randomUUID()}/${name.replace(/[^\w.-]+/g, "-")}`;
  const put = new PutObjectCommand({ Bucket: BUCKET, Key: key, ContentType: type, ContentLength: bytes });
  const url = await getSignedUrl(s3, put, { expiresIn: 600, signableHeaders: new Set(["content-type"]) });
  return { url, headers: { "content-type": type }, link: `${PUBLIC_URL}/${key}` };
}

createServer(async (request, response) => {
  const send = (status: number, body: object) =>
    response.writeHead(status, { "content-type": "application/json" }).end(JSON.stringify(body));

  if (!isAllowed(request.headers.authorization)) return send(401, { error: "Wrong token." });
  if (request.method === "GET") return send(200, {});

  const file = (await json(request)) as File;
  if (file.bytes > 50_000_000) return send(413, { error: "Files can have at most 50 MB." });
  send(201, await createUpload(file));
}).listen(8080);
```

Choose a long random token, and run the service with it and the bucket's key:

```sh
MEDIA_TOKEN=... BUCKET=acme-media PUBLIC_URL=https://media.acme.example \
  S3_ENDPOINT=https://account.r2.cloudflarestorage.com \
  AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=... node media.mts
```

Serve it over HTTPS, then seal the same token and save the service's URL:

```sh
wardrik vault put MEDIA_TOKEN --for api_key
```

```yaml title="settings.yaml"
media:
  url: https://uploads.acme.example
```

Wardrik sends the token as `Authorization: Bearer TOKEN`, and makes two kinds of requests to the URL:

| Request | Your service answers |
| --- | --- |
| `POST` with `{"name": "login.png", "type": "image/png", "bytes": 48213}` | `200` or `201` with the fields below |
| `GET` | `200` if it accepts the token; the Health page uses this |

| Field | Description |
| --- | --- |
| `url` | required; where the computer uploads the file, with one `PUT` request |
| `headers` | the headers to send with the upload |
| `link` | required; where anyone can open the file |
| `expires_at` | when you delete the file, as `2027-01-14T09:30:00Z`; the agent's link then shows the date |

- To refuse a file, answer another status with `{"error": "..."}`. The agent reads the message.
- Wardrik doesn't delete files that your service keeps. Delete old ones yourself, for example with a
  lifecycle rule on the bucket.

## Limit what it reaches

A computer can reach every domain unless you list the ones it needs:

```sh
wardrik computer save app --image node:24-bookworm --network github.com --network registry.npmjs.org
```

`--setup` commands can always reach every domain. The computer can also reach the hosts that its image's registry serves the
image from, so you don't list those.

## Choose who can use it

- A computer belongs to an org or a person. Use `--org ORG` or `--user USER` to say whose it is.
- For each name, an agent gets its owner's computer. If its owner has none, it gets one that a
  [role](/run/orgs/#roles-and-bindings) with the verb `use` on `computer` lets it use. If there is
  none, it gets the deployment's.
- Everyone can save computers for their own agents, and those use the deployment's Sprites token.

To set computers in a file instead, use [`computers` in `config.yaml`](/reference/config/#computers).
Those can't be changed while Wardrik runs.
