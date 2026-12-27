# Changelog

## Unreleased

- `@wardrik.rule(name)` answers an app rule, code in your app that decides a tool call before it
  runs, over the worker's socket. `wardrik.endpoint(secret=..., credentials=...)` returns an ASGI
  app that answers app rules and credential requests for the deployment's broker.
- The types `CallDecide` and `CallDecision`, what the deployment sends an app rule about a tool
  call and what the app rule answers, and `app_rule` on `Decision`.

## 0.1.2 (2026-12-27)

- The event type `wardrik.interrupt.decided`, which the audit log has for each approval and denial.

## 0.1.1 (2026-12-26)

- `wardrik.ai` connects an agent to the `useChat` hook of the AI SDK. `stream_ui_messages` answers the
  hook's requests, with tool approvals in the chat, and `load_ui_messages` loads a conversation's
  history. Both work with the async and the blocking client. See
  [Chat with the AI SDK](https://docs.wardrik.tech/build/ai-sdk/).

## 0.1.0 (2026-12-26)

- The first release: `Wardrik` and `AsyncWardrik`, a typed method for every operation of the HTTP
  API, streams that reconnect, and tools that agents call in your app.
