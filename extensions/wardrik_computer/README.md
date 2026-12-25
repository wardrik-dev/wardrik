# WardrikComputer

Gives [Wardrik](https://hexdocs.pm/wardrik) agents computers. Each piece of work gets a Linux
computer of its own, where the agent runs commands, starts an app, checks it in a browser, and
deletes everything when the work is done.

```elixir
def deps do
  [
    {:wardrik_computer, "~> 0.1.0"}
  ]
end
```

## Usage

You need a [Sprites](https://docs.fly.io/sprites) access token, from an organization that has
Sprites 2 with custom images. `fly tokens create sprites --org ORG --expiry 720h` creates one. Set `SPRITES_TOKEN` and `ANTHROPIC_API_KEY` before starting a fresh
IEx session.

```elixir
Mix.install([{:wardrik_computer, "~> 0.1.0"}])

children = [
  {WardrikCore.Backends.MemoryStore, name: :agents},
  {WardrikCore, backend: {WardrikCore.Backends.MemoryStore, name: :agents}},
  {WardrikComputer,
   name: MyApp.Computers,
   adapter: {WardrikComputer.Sprites, token: System.fetch_env!("SPRITES_TOKEN")},
   templates: [
     app: [
       image: "mcr.microsoft.com/playwright:v1.66.0-noble",
       setup: ["apt-get update && apt-get install -y postgresql"],
       cpus: 4,
       memory_gb: 8
     ]
   ]}
]

{:ok, _supervisor} = Supervisor.start_link(children, strategy: :rest_for_one)

{:ok, agent} =
  WardrikCore.start_agent(
    agent_id: "agt_builder",
    model: "anthropic:claude-haiku-4-5",
    capabilities: [{WardrikComputer, name: MyApp.Computers, template: :app}]
  )
```

## With Wardrik

Start `WardrikComputer` before your runtime, and register the capability in `config/runtime.exs`:

```elixir
config :my_app, MyApp.AgentRuntime,
  capabilities: [computer: {WardrikComputer, name: MyApp.Computers, template: :app}]
```

Enable `computer` in the agent's definition. Use the scope returned by your runtime's `as/2`:

```elixir
scope = MyApp.AgentRuntime.as("maria")

Wardrik.Agent.define(scope, "agt_builder",
  model: "anthropic:claude-haiku-4-5",
  tools: ["computer"]
)
```

See [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) for runtime setup.

## Tools

| Tool | What it does |
|---|---|
| `computer_run` | Runs a shell command. Returns its exit status and output. |
| `computer_write` | Writes a text file. |
| `computer_view` | Shows the model a PNG, JPEG, GIF or WebP image of up to 2 MB, such as a screenshot. |
| `computer_share` | Gives an image or video a link that others can open. It needs [storage](#screenshots-and-videos). |
| `computer_serve` | Starts an app that answers HTTP, and returns its URL. |
| `computer_delete` | Deletes the computer and its files. |

Every tool takes `work`, a short name such as `fix-login`. The same name in the same conversation
finds the same computer. The first call with a new name creates it from the template.

## Templates

A template is what a computer starts as: an image, the commands that set it up, its size, and the
domains it reaches. `setup` runs once, and every computer starts from the result.

```elixir
templates: [
  app: [
    image: "node:24-bookworm",
    setup: ["npm install -g pnpm"],
    network: ["github.com", "registry.npmjs.org"]
  ]
]
```

All options are in `WardrikComputer.Template`.

`WardrikComputer.Sprites.base_template/0` gives a template that can build and check most projects
from scratch. It starts from the Sprites base image, and adds Postgres, Redis, Docker and Playwright
with Chromium:

```elixir
templates: [linux: WardrikComputer.Sprites.base_template()]
```

To run computers from templates that you keep elsewhere, such as in a database, pass a
`WardrikComputer.Template` to `WardrikComputer.build_tools/3` from a capability of your own.

### Secrets

`secrets` gives commands environment variables, such as a GitHub token. Each one is fetched again for
each command, from the agent's [credentials or keys](https://hexdocs.pm/wardrik_core), so a token may
expire soon.

```elixir
templates: [
  app: [
    image: "my-registry.example.com/node-with-gh:24",
    setup: ["gh auth setup-git --hostname github.com --force"],
    secrets: %{"GH_TOKEN" => {:credential, "github"}}
  ]
]
```

`gh` reads `GH_TOKEN`. After that `setup` command, `git` does too, so an agent can clone a private
repository, push a branch and open a pull request. To limit an agent to one repository, have your
[credential broker](https://hexdocs.pm/wardrik/Wardrik.Credentials.Broker.html) answer with a GitHub
App installation token for that repository. The broker is told which agent asks.

## Screenshots and videos

Agents are told to say in a pull request what they checked, what they saw, and what they didn't
test. With `storage`, they can also show it: `computer_share` uploads a screenshot or video from
the computer to your S3 bucket, and returns Markdown for the pull request.

```elixir
{WardrikComputer,
 name: MyApp.Computers,
 storage:
   {WardrikComputer.Bucket,
    bucket: "acme-media",
    endpoint: "https://<account>.r2.cloudflarestorage.com",
    access_key_id: System.fetch_env!("MEDIA_ACCESS_KEY_ID"),
    secret_access_key: System.fetch_env!("MEDIA_SECRET_ACCESS_KEY"),
    public_url: "https://media.acme.com"},
 adapter: {WardrikComputer.Sprites, token: System.fetch_env!("SPRITES_TOKEN")},
 templates: [app: [image: "mcr.microsoft.com/playwright:v1.66.0-noble"]]}
```

- **Anyone with a link can open the file**, without signing in. GitHub shows an image in a pull
  request only if that's so. Nobody can guess a link. To have a person approve each file first, use
  a policy rule for `computer_share`.
- Files are deleted after 30 days. Change this with `keep_days`. The Markdown gives the date under each
  file, so people who read the pull request know how long it stays.
- A cache in front of the bucket may serve a deleted file for a while longer, such as four hours on a
  Cloudflare custom domain. To remove a file at once, also purge it from the cache.
- The bucket needs public reads, at an address that nothing else uses, such as a custom domain on
  Cloudflare R2. Its key needs to read, write, list and delete objects in this bucket only.
- The computer uploads the file with `curl`, and never holds the bucket's key. A template with
  `:network` rules must also name the host of the bucket's `endpoint`.

If this deployment shouldn't hold a bucket's keys, use `WardrikComputer.MediaService` as the storage. It
asks an HTTP service of yours for each upload link:

```elixir
storage:
  {WardrikComputer.MediaService,
   url: "https://media.acme.com/uploads", token: System.fetch_env!("MEDIA_TOKEN")}
```

Implement `WardrikComputer.Storage` to keep files somewhere else.

### Pictures of a page

Every computer has two commands for the agent, which need Playwright with Chromium in the image or
the template's `setup`:

```sh
wardrik-app-screenshot http://localhost:3000 page.png --click 'text=Log in'
wardrik-app-record http://localhost:3000 page.gif --click 'text=Log in' --wait 500
```

- They run the steps in order, then say what they saved and which errors the page logged. They fail
  if the page doesn't load or a step doesn't work. `--help` lists the steps.
- GitHub plays a `.gif` in a pull request, and shows a `.webm` as a link. A `.gif` needs `ffmpeg`,
  so add `apt-get update && apt-get install -y ffmpeg` to `setup`.

## Workflow steps

`WardrikComputer.Runner` runs the shell steps of a workflow in computers. Each machine of a
workflow run gets one computer, made from one template, so every step of that machine sees the
files that earlier steps wrote.

```elixir
{WardrikComputer.Runner, name: MyApp.Computers, template: :app}
```

A step runs once for each key, as the model's commands do. The template's secrets aren't given to
steps. A step gets only the environment variables that the workflow gives it.

## Restarts and cleanup

- If Wardrik restarts while a command runs, the command keeps running, and the call waits for it
  again. The command doesn't run twice.
- If the computer itself restarts while a command runs, the call fails and says so. The model decides
  what to do next.
- A computer not used for 7 days is deleted, with its files. Change this with `:unused`.

## Security

- The agent can read everything in its computer, including the secrets its commands get. Give it
  narrow credentials that expire soon. A secret's value is replaced with its name in what a command
  prints, but a command can encode it, write it to a file or send it somewhere.
- A [policy](https://hexdocs.pm/wardrik_core) rule can match the text of a command, but the model can
  write the same command another way. To limit what a computer reaches, use the template's
  `:network`.
- Output and images carry the label `"outside"`, so a policy can require approval for what the agent
  does after it reads them.

## Other providers

`WardrikComputer.Adapter` has six callbacks: open, run, write, serve, delete and list. Implement them
to run computers somewhere else, and pass your module as `adapter: {MyApp.Machines, opts}`.

## Related

- [Run Wardrik](https://hexdocs.pm/wardrik/running-wardrik.html) sets up the runtime that agents run
  in.
- [WardrikACP](https://hexdocs.pm/wardrik_acp) lets agents use coding agents on the machine Wardrik
  runs on.
- [WardrikLua](https://hexdocs.pm/wardrik_lua) runs an agent's Lua scripts without a computer.

## License

Apache-2.0
