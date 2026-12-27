class PastQuestionsTool < ApplicationTool
  description "Lists the questions this person asked before, newest first"
  parameter :limit, type: :integer, description: "How many questions to list, 10 by default", required: false
  read_only

  def execute(limit: 10)
    user.messages.where(role: "user").order(id: :desc).limit(limit).pluck(:content)
  end

  private

  def user = User.find_by!(agent_id: context.agent)
end
