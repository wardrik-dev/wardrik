class CreateAgents < ActiveRecord::Migration[8.1]
  def change
    create_table :agents do |t|
      t.references :user, null: false, foreign_key: true
      t.string :name, null: false
      t.string :wardrik_id, null: false, index: { unique: true }
      t.timestamps
    end
  end
end
