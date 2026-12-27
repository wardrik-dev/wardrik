class MessagesController < ApplicationController
  def create
    @conversation = current_user.conversations.find(params[:conversation_id])
    @content = params.require(:content)
    ReplyJob.perform_later(@conversation, @content)
  end
end
