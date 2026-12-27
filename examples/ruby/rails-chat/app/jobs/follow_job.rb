class FollowJob < ApplicationJob
  queue_as :default

  def perform(conversation, after)
    conversation.follow(after)
  end
end
