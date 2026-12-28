class DeleteNotesTool < ApplicationTool
  description "Deletes all of this person's notes"
  before_execute :confirm_deleting

  def execute
    "Deleted #{describe_notes(user.notes.destroy_all.size)}."
  end

  private

  def confirm_deleting
    confirm "Delete your #{describe_notes(user.notes.count)}? This can't be undone.", phrase: "DELETE"
  end

  def describe_notes(count) = "#{count} #{"note".pluralize(count)}"
end
