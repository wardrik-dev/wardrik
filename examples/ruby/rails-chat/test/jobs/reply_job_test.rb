require "test_helper"

class ReplyJobTest < ActiveJob::TestCase
  include Turbo::Broadcastable::TestHelper

  setup do
    @answer = conversations(:notes).messages.create!(role: "assistant", status: "streaming")
  end

  test "streams the reply into the message" do
    stub_ask
    stub_events("c1", started, delta("Hello, "), delta("Ana."), event("wardrik.run.completed"))

    ReplyJob.perform_now(@answer, "Hi")

    @answer.reload
    assert_equal [ "completed", "Hello, Ana.", "run1" ], [ @answer.status, @answer.content, @answer.run ]
    assert_turbo_stream_broadcasts conversations(:notes)
  end

  test "keeps the calls that wait for a person" do
    stub_ask
    stub_events("c1", started, delta("Saving it."),
      event("wardrik.run.interrupted", interrupts: [ { id: "call_1", name: "write_file", message: "write_file needs your approval.", arguments: { path: "notes.txt" } } ]))

    ReplyJob.perform_now(@answer, "Save a note")

    @answer.reload
    assert @answer.waiting?
    assert_equal [ "call_1" ], @answer.interrupts.map { |interrupt| interrupt["id"] }
    assert_equal "c12", @answer.cursor
  end

  test "follows the run after a person answers" do
    message = messages(:waiting)
    stub_events("c11", delta(" Saved."), event("wardrik.run.completed"))

    FollowJob.perform_now(message)

    message.reload
    assert_equal [ "completed", "I'll save that note. Saved." ], [ message.status, message.content ]
  end
end
