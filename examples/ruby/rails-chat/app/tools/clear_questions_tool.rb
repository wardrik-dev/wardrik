class ClearQuestionsTool < ApplicationTool
  description "Deletes the questions this person asked before"
  before_execute :confirm_clearing

  def execute
    count = questions.destroy_all.size
    "Deleted #{count} questions."
  end

  private

  def confirm_clearing
    confirm "Delete your #{questions.count} past questions?"
  end

  def questions = Agent.find_by!(wardrik_id: context.agent).user.messages.where(role: "user")
end
