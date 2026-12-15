# Changelog

## 0.1.0

- The first release. Each piece of an agent's work gets a computer of its own, with the tools
  `computer_run`, `computer_write`, `computer_view`, `computer_serve` and `computer_delete`.
- `WardrikComputer.Sprites` runs computers on Sprites. Write a `WardrikComputer.Adapter` to run them
  elsewhere.
- A template's `secrets` gives commands environment variables from the agent's credentials and keys,
  such as a GitHub token.
- Requires `wardrik_core` 0.1.0.
