# Changelog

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
