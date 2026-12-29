defmodule Wardrik.Event do
  @moduledoc """
  Something that happened, such as a run that finished or a file that an agent wrote. It has the
  form of a CloudEvent, a standard way to describe events.
  [Events](https://hexdocs.pm/wardrik/events.html) reads and follows them.

  `type` is like `"wardrik.run.completed"`, and `data` follows the protocol's schema for that type.
  An app's own event has its own type, such as `"my_app.refund.issued"`, and its own `data`. See
  `Wardrik.record_event/3`.

  `agent` and `conversation` name the log the event is in. `conversation` is `nil` for the agent's
  own log.
  """

  use Wardrik.Type,
    schema: ["cloudevent"],
    fields: [
      id: "id",
      type: "type",
      source: "source",
      agent: "agent",
      conversation: "conversation",
      subject: "subject",
      time: {"time", :datetime},
      sequence: "sequence",
      data: "data",
      dataschema: "dataschema",
      datacontenttype: "datacontenttype",
      specversion: "specversion",
      traceparent: "traceparent",
      tracestate: "tracestate",
      parentspanid: "parentspanid"
    ]
end
