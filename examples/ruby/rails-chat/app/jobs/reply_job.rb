class ReplyJob < ApplicationJob
  queue_as :default

  def perform(message, content)
    stream = message.user.agent.stream(content)
    message.write(stream)
  end
end
