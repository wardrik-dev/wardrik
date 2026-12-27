# Contributing to Wardrik

Ask questions and suggest features in
[Discussions](https://github.com/wardrik-dev/wardrik/discussions). Report bugs in
[Issues](https://github.com/wardrik-dev/wardrik/issues). Report a vulnerability privately, as
[SECURITY.md](SECURITY.md) describes.

Before you write a large change, or one that changes what users can do, open a discussion or an
issue that describes the change. [AGENTS.md](AGENTS.md) holds the conventions for code, docs and
pull requests. They apply to people and to coding agents.

## Layout

| Directory | What it holds |
| --- | --- |
| `packages/` | Wardrik itself. `wardrik_daemon` is the server that people install. It runs `wardrik`, `wardrik_core`, `wardrik_protocol` and `wardrik_a2ui`. |
| `extensions/` | Packages that add to Wardrik: channels, tools, harnesses, the gateway and the web dashboard. |
| `sdk/typescript` | The TypeScript SDK, `@wardrik/sdk` on npm. |
| `sdk/python` | The Python SDK, `wardrik` on PyPI. |
| `sdk/ruby` | The Ruby SDK, the `wardrik` gem on RubyGems. |
| `docs/` | The source of [docs.wardrik.tech](https://docs.wardrik.tech). |

Each Elixir package is its own Hex package, with its own version and CHANGELOG.
[VERSIONING.md](VERSIONING.md) says what a release promises and how changelogs are written.

## Develop

You need Elixir 1.20 and OTP 28. Each package takes the others from this repository. Run the checks
in the package that you change:

```sh
cd packages/wardrik
mix deps.get
mix precommit
```

`WARDRIK_HEX=1` takes the other packages from Hex instead, as publishing does.

For the TypeScript SDK, you need Node 22.18 or later:

```sh
cd sdk/typescript
npm ci
npm run check
```

For the Python SDK, you need [uv](https://docs.astral.sh/uv/):

```sh
cd sdk/python
uv run scripts/check.py
```

For the Ruby SDK, you need Ruby 3.2 or later:

```sh
cd sdk/ruby
bundle install
bundle exec rake check
```

Every SDK is generated from `wardrik_protocol`. After the protocol changes, regenerate each one:
`npm run generate` in `sdk/typescript`, `uv run scripts/generate.py` in `sdk/python`, and
`bundle exec rake generate` in `sdk/ruby`.

## Release

`scripts/release.sh` publishes each package whose version isn't on Hex, npm, PyPI or RubyGems yet,
then tags it `<name>-v<version>`, such as `typescript-v0.1.28` and `ruby-v0.1.0` for the SDKs. A
`wardrik_daemon-v*` tag builds the server's release. The Release workflow runs the script when a
release pull request merges, and waits for a maintainer to approve the run.
Several release pull requests can merge before one approval releases them all.

- A release pull request bumps every SDK whenever it bumps `wardrik_protocol`, because each SDK is
  generated from it. If an SDK isn't bumped, the script's dry run reports a problem.
- The dry run prints the pull request's title, such as "Release wardrik_protocol 0.1.23,
  wardrik_daemon 0.1.40, the SDK 0.1.29 and the Ruby SDK 0.1.1".
