class FollowJob < ApplicationJob
  queue_as :default

  def perform(message)
    stream = message.user.agent.follow(message.run, after: message.cursor)
    message.write(stream)
  end
end
