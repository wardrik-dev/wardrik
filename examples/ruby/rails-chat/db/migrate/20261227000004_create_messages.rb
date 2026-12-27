class CreateMessages < ActiveRecord::Migration[8.1]
  def change
    create_table :messages do |t|
      t.references :conversation, null: false, foreign_key: true
      t.string :role, null: false
      t.text :content, null: false, default: ""
      t.string :status, null: false, default: "completed"
      t.string :run
      t.string :cursor
      t.json :interrupts, null: false, default: []
      t.timestamps
    end
  end
end
