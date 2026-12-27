class SaveNoteTool < ApplicationTool
  description "Saves a note for this person"
  parameter :body, description: "The note's text"

  def execute(body:)
    user.notes.create!(body: body)
    "Saved the note."
  end
end
