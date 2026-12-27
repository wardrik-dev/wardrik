class DeleteNotesTool < ApplicationTool
  description "Deletes all of this person's notes"
  before_execute :confirm_deleting

  def execute
    "Deleted #{user.notes.destroy_all.size} notes."
  end

  private

  def confirm_deleting
    confirm "Delete your #{user.notes.count} notes?"
  end
end
