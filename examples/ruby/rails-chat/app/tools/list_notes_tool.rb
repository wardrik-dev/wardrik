class ListNotesTool < ApplicationTool
  description "Lists this person's notes, newest first"
  parameter :limit, type: :integer, description: "How many notes to list, 10 by default", required: false
  read_only

  def execute(limit: 10)
    user.notes.order(id: :desc).limit(limit).pluck(:body)
  end
end
