# Versions and changelogs

Wardrik left its release candidates with 0.1.0. Releases since then keep what you stored, and they
rarely ask you to change anything. This file says what a release promises and how its changelog
tells you what changed.

## What every release keeps

- **Your stored data.** A release reads everything that 0.1.0-rc.14 or a later release stored. You
  never empty the store, export it or convert it to upgrade. Each release is tested against data
  that earlier releases wrote before it is published.
- **Rollback.** A new release installs next to the old one. To roll back, install the previous
  release and restart the daemon.
- **Skipped releases.** You can skip releases. Take the steps for the releases in between together.

The one exception so far is described in
[To 0.1.8](https://docs.wardrik.tech/run/upgrade-and-back-up/#to-018-the-knowledge-option-and-what-people-own).

## What a 0.1 release can change

Wardrik is at 0.1 and still growing. Most releases only add features and fix bugs. A release can
still change `config.yaml`, agent files, the CLI, the HTTP API, the SDKs or an Elixir
package's API in a way that needs you to act. When a release does:

1. The changelog line starts with **Breaking:** and says what to change.
2. [Upgrade and back up](https://docs.wardrik.tech/run/upgrade-and-back-up/#steps-for-some-releases)
   has a section for that release with the steps.
3. Where it can, `wardrik doctor` names the setting or the file to change.

Removing or renaming an HTTP route, an API field, a CLI command or a configuration key is a breaking
change. Adding one isn't.

## Changelogs

Each Elixir package and each SDK has its own version and its own `CHANGELOG.md`. A release
bumps only the packages that changed.

| Package | Changelog |
| --- | --- |
| The server, `wardrik_daemon` | [packages/wardrik_daemon/CHANGELOG.md](packages/wardrik_daemon/CHANGELOG.md) |
| The TypeScript SDK, `@wardrik/sdk` | [sdk/typescript/CHANGELOG.md](sdk/typescript/CHANGELOG.md) |
| The Python SDK, `wardrik` | [sdk/python/CHANGELOG.md](sdk/python/CHANGELOG.md) |
| The Ruby SDK, `wardrik` | [sdk/ruby/CHANGELOG.md](sdk/ruby/CHANGELOG.md) |
| Each other package | `CHANGELOG.md` in the package's directory under `packages/` or `extensions/` |

- Every change that users can notice has a line in the changelog of each package that it changes.
- Lines are written for the people who run or build on Wardrik. They say what you can do now, or
  what behaves differently, not how the code changed.
- The server's changelog covers everything that people who run the server notice. When the change
  comes from another package, the line names that package's version, such as "See wardrik 0.1.25."
- Changes wait under `## Unreleased` until the next release names its version and date.

## Releases

Small releases come out often, usually several a week. Security fixes go into the newest release.
[SECURITY.md](SECURITY.md) describes how to report one.

In production, name an exact version in your image tag or your install command, and upgrade when
you choose to. Read the server's changelog from your version to the new one first, and look for **Breaking:**.
