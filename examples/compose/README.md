# Wardrik in Docker Compose

This example runs Wardrik next to an app. The app gives an agent a function to call, and asks the
agent a question.

```sh
cp .env.example .env    # then fill it in
docker compose up --build
```

The app prints the agent's answer about order 1042. The agent gets the answer by calling
`find_order`, which runs in the app.

- The app in `app/` uses the TypeScript SDK. To run the Python app instead, set `build: ./app-python` in
  `compose.yaml`. To run the Ruby app, set `build: ./app-ruby`.
- `WARDRIK_PASSWORD` sets the admin's password the first time Wardrik starts. To change it later, run
  `docker compose exec wardrik wardrik password`.
- `compose.postgres.yaml` keeps the store in Postgres instead of a volume. It needs Docker Compose
  2.23.1 or later.

See [Connect your app](https://docs.wardrik.tech/getting-started/connect-your-app/).
