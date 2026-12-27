demo = User.find_or_create_by!(name: "Demo")
%w[Notes Research].each do |name|
  demo.agents.start!(name: name) unless demo.agents.exists?(name: name)
end
