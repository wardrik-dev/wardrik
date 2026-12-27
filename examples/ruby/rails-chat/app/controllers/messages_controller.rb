class MessagesController < ApplicationController
  before_action :find_conversation

  # Shows the page of messages before the message `before`, in place of the Older messages link.
  def index
    @before = params.require(:before)
    @timeline = @conversation.timeline(before: @before)
  end

  def create
    @content = params.require(:content)
    ReplyJob.perform_later(@conversation, @content)
  end

  private

  def find_conversation
    @conversation = current_user.conversations.find(params[:conversation_id])
  end
end
