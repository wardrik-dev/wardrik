class ApplicationTool < Wardrik::Tool
  private

  def user = Agent.find_by!(wardrik_id: context.agent).user
end
