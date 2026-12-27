class ReplyJob < ApplicationJob
  queue_as :default

  def perform(conversation, content)
    conversation.reply(content)
  end
end
