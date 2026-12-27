class LiveRepliesController < ApplicationController
  include ActionController::Live

  before_action :find_conversation

  def new
  end

  def show
    response.headers["Content-Type"] = "text/event-stream"
    response.headers["Cache-Control"] = "no-cache"
    sse = SSE.new(response.stream)
    stream = open_stream
    stream.text.each { |delta| sse.write({ delta: delta }, event: "delta", id: resume_id(stream)) }
    sse.write(stream.reply.to_h, event: "reply")
  ensure
    sse&.close
  end

  private

  def open_stream
    run, cursor = request.headers["Last-Event-ID"].to_s.split(":", 2)
    agent = @conversation.wardrik
    cursor.present? ? agent.follow(run, after: cursor) : agent.stream(params.require(:content))
  end

  def find_conversation
    @conversation = current_user.conversations.find(params[:conversation_id])
  end

  def resume_id(stream) = "#{stream.run}:#{stream.cursor}"
end
