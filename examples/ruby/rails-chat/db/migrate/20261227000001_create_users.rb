class CreateUsers < ActiveRecord::Migration[8.1]
  def change
    create_table :users do |t|
      t.string :name, null: false, index: { unique: true }
      t.string :agent_id
      t.timestamps
    end
  end
end
