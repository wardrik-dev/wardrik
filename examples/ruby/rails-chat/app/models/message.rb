class Message < ApplicationRecord
  BROADCAST_EVERY = 0.1

  belongs_to :conversation

  validates :role, inclusion: { in: %w[user assistant] }

  scope :ordered, -> { order(:id) }

  def waiting? = status == "waiting"

  def streaming? = status == "streaming"

  def write(stream)
    text = content.dup
    sent_at = monotonic_now
    stream.text.each do |delta|
      text << delta
      next if monotonic_now - sent_at < BROADCAST_EVERY

      broadcast_text(text)
      sent_at = monotonic_now
    end
    finish(stream, text)
  end

  def answer(interrupt_id)
    update!(interrupts: interrupts.reject { |interrupt| interrupt["id"] == interrupt_id })
    return broadcast_message if interrupts.any?

    update!(status: "streaming")
    broadcast_message
    FollowJob.perform_later(self)
  end

  private

  def finish(stream, text)
    reply = stream.reply
    update!(
      content: text.presence || reply.text.to_s,
      status: reply.status,
      run: reply.run,
      cursor: stream.cursor,
      interrupts: reply.interrupts.map { |interrupt| interrupt.to_h.slice(:id, :name, :message, :arguments).deep_stringify_keys }
    )
    broadcast_message
  end

  def broadcast_text(text)
    Turbo::StreamsChannel.broadcast_update_to(conversation, target: "message_#{id}_content", html: ERB::Util.html_escape(text))
  end

  def broadcast_message
    broadcast_replace_to conversation, partial: "messages/message", locals: { message: self }
  end

  def monotonic_now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
end
