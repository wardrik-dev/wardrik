class Conversation < ApplicationRecord
  BROADCAST_EVERY = 0.1
  PAGE_SIZE = 20
  RUN_ENDINGS = Wardrik::RunStream::STATUSES.keys.freeze

  belongs_to :agent

  attribute :wardrik_id, default: -> { Wardrik.new_conversation_id }

  def wardrik = agent.user.wardrik.agent(agent.wardrik_id, conversation: wardrik_id)

  # Reads the newest messages of the conversation from the deployment, or the messages before the
  # message `before`. `more` says whether older messages remain.
  def timeline(before: nil) = wardrik.timeline(limit: PAGE_SIZE, before:)

  # Streams a reply to `content` into the page, then refreshes the page from the deployment.
  def reply(content)
    stream = wardrik.stream(content)
    broadcast_text(stream.text)
  end

  # Approves one waiting call, with the phrase the person typed for a call that asks for one. When
  # it was the run's last waiting call, the run goes on and its reply streams into the page.
  def approve(interrupt_id, phrase: nil) = answer { wardrik.approve(interrupt_id, **{ phrase: }.compact) }

  # Denies one waiting call. The model reads the reason.
  def deny(interrupt_id) = answer { wardrik.deny(interrupt_id, reason: "The person denied it.") }

  # Streams the rest of the run that goes on after `after`, then refreshes the page.
  def follow(after)
    broadcast_text(run_text(after))
  end

  private

  def answer
    after = wardrik.read.cursor
    yield
    wardrik.read.interrupts.empty? ? FollowJob.perform_later(self, after) : broadcast_refresh
  end

  def run_text(after)
    Enumerator.new do |text|
      wardrik.stream_events(after: after).each do |event|
        break if RUN_ENDINGS.include?(event.type)

        text << event.data.delta if event.type == "wardrik.message.delta"
      end
    end
  end

  def broadcast_text(deltas)
    text = +""
    sent_at = monotonic_now
    deltas.each do |delta|
      text << delta
      next if monotonic_now - sent_at < BROADCAST_EVERY

      broadcast_update_to self, target: "reply", html: ERB::Util.html_escape(text)
      sent_at = monotonic_now
    end
    broadcast_refresh
  end

  def monotonic_now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
