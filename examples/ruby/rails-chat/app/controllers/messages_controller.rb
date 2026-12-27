class MessagesController < ApplicationController
  def create
    @conversation = current_user.conversations.find(params[:conversation_id])
    content = params.require(:content)
    @question = @conversation.messages.create!(role: "user", content: content)
    @answer = @conversation.messages.create!(role: "assistant", status: "streaming")
    ReplyJob.perform_later(@answer, content)
  end
end
