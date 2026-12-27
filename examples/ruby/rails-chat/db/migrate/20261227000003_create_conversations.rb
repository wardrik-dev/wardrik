class CreateConversations < ActiveRecord::Migration[8.1]
  def change
    create_table :conversations do |t|
      t.references :agent, null: false, foreign_key: true
      t.string :wardrik_id, null: false, index: { unique: true }
      t.timestamps
    end
  end
end
