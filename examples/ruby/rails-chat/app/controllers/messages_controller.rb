class MessagesController < ApplicationController
  def index
    @messages = current_user.messages.ordered
  end

  def create
    content = params.require(:content)
    @question = current_user.messages.create!(role: "user", content: content)
    @answer = current_user.messages.create!(role: "assistant", status: "streaming")
    ReplyJob.perform_later(@answer, content)
  end
end
