# Wardrik

Runs agents with tool policies, approval checks, spending limits, and event logs.

- [Docs](https://docs.wardrik.tech)
- [Install the daemon](packages/wardrik_daemon#readme)
- [Wardrik Cloud](https://cloud.wardrik.tech), which hosts your agents for you

## Layout

| Directory | What it holds |
| --- | --- |
| `packages/` | Wardrik itself: `wardrik`, `wardrik_core`, `wardrik_protocol` and `wardrik_daemon`, and `wardrik_a2ui`, which applies the UI that agents describe in A2UI. |
| `extensions/` | Packages that add to Wardrik: channels, tools, harnesses, the gateway, the web dashboard. |
| `sdk/typescript` | The TypeScript SDK, `@wardrik/sdk` on npm. |
| `docs/` | The source of [docs.wardrik.tech](https://docs.wardrik.tech). |

Each Elixir package is its own Hex package, with its own version and CHANGELOG.

## Develop

Each package takes the others from this repository. Run the gate in the package you change:

```sh
cd packages/wardrik
mix deps.get
mix precommit
```

`WARDRIK_HEX=1` takes them from Hex instead, as publishing does.

[AGENTS.md](AGENTS.md) holds the conventions for code, docs and pull requests.

## Release

`scripts/release.sh` publishes each package whose version isn't on Hex or npm yet, then tags it
`<name>-v<version>`. A `wardrik_daemon-v*` tag builds the daemon's release. The Release workflow
runs it when a release pull request merges, and waits for a maintainer to approve the run. Several
release pull requests can merge before one approval releases them all.

## License

Apache 2.0.
