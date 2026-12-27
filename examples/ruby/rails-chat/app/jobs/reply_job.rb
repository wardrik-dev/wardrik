class ReplyJob < ApplicationJob
  queue_as :default

  def perform(message, content)
    stream = message.conversation.wardrik.stream(content)
    message.write(stream)
  end
end
