## Gateway benchmark

| Concurrent callers | Calls per second | Time per call |
| --- | --- | --- |
| 100 | 299,000–339,000 | 3.0–3.3 µs |
| 1,000 | 254,000–290,000 | 3.4–3.9 µs |
| 5,000 | 160,000–214,000 | 4.7–6.2 µs |

Gateway overhead per model call, from `mix run bench/gateway.exs` from the repository root: AMD Ryzen AI Max+ 395 (32
threads), Elixir 1.20, OTP 28, range of five runs.
