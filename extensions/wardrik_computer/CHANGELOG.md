# Changelog

## Unreleased

## 0.1.9 (2026-12-29)

- The documentation says what the package is for and how it relates to a web app, and the README lists what
  to read next. The modules in the sidebar are grouped by what you use them for.

## 0.1.8 (2026-12-29)

- The documentation starts with what the package does, without a notice about incomplete examples.

## 0.1.7 (2026-12-28)

- Option docs, tool descriptions and the README read more plainly.

## 0.1.6 (2026-12-27)

- `WardrikComputer.Kubernetes` runs computers as pods in a Kubernetes cluster, one pod for each
  computer, with commands over `exec`. It connects with a kubeconfig or the service account of the
  pod that it runs in. Commands' environment variables and written files go on standard input, so
  they never appear in a request's URL. It can't limit a pod to domains, so a template with
  `:network` rules doesn't open. See its moduledoc for what else works differently from Sprites.

## 0.1.5 (2026-12-24)

- `WardrikComputer.prepare/2` runs a template's setup now, so that the next computer starts in
  seconds. If the setup fails, the error says which command failed and what it printed.
- `WardrikComputer.Sprites` takes `:registries`: the private registries that images come from, each
  with the name of the key that holds its login. A template with `:network` rules also reaches the
  hosts that its image's registry serves the image from.
- `WardrikComputer.Devcontainer.read/1` turns a `devcontainer.json` into a template's options: its
  `image`, and its `postCreateCommand` as `:setup`.

## 0.1.4 (2026-12-24)

- `WardrikComputer.Sprites.base_template/0` gives a template that can build and check most projects
  from scratch: the Sprites base image, plus Postgres, Redis, Docker, ffmpeg, cmake, pnpm, and
  Playwright with Chromium.

## 0.1.3 (2026-12-23)

- A failed share says to tell the person who runs the deployment.

## 0.1.2 (2026-12-22)

- `WardrikComputer.Runner` runs workflow steps in computers, one computer for each machine.

## 0.1.1 (2026-12-17)

- `WardrikComputer.build_tools/3` returns the tools for a template that isn't in `:templates`, such as one
  that a user saved. `:templates` can now be empty.
- `WardrikComputer.Sprites` takes `:keys` and `:principal` instead of `:token`, to look up the token for each
  request.
- `WardrikComputer.Bucket` and `WardrikComputer.MediaService` take `:keys` and `:principal` instead of
  their keys, to look them up for each request.
- A template's secret can name the `Wardrik.Keys` that holds its key, as `{:key, name, {module, opts}}`.

## 0.1.0 (2026-12-16)

- The first release. Each piece of an agent's work gets a computer of its own, with the tools
  `computer_run`, `computer_write`, `computer_view`, `computer_serve` and `computer_delete`.
- `WardrikComputer.Sprites` runs computers on Sprites. Write a `WardrikComputer.Adapter` to run them
  elsewhere.
- A template's `secrets` gives commands environment variables from the agent's credentials and keys,
  such as a GitHub token.
- `storage` adds `computer_share`, which gives a screenshot or video a link for a pull request.
  `WardrikComputer.Bucket` keeps the files in an S3 bucket for 30 days.
  `WardrikComputer.MediaService` asks an HTTP service for each upload link instead. Write a
  `WardrikComputer.Storage` to keep the files elsewhere. The Markdown for a file says until which date
  it's available.
- Computers have the commands `wardrik-app-screenshot` and `wardrik-app-record`, which take pictures
  of a page with Playwright.
- Requires `wardrik_core` 0.1.0.
