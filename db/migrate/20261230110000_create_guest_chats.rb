class CreateGuestChats < ActiveRecord::Migration[8.1]
  def change
    create_table :guest_chats, id: :uuid do |t|
      t.string :token_digest, null: false, index: { unique: true }
      t.jsonb :car, null: false
      t.jsonb :transcript, null: false, default: []
      # Set when the visitor registers, so the chat is waiting for them even if
      # they open the verification link in another browser.
      t.references :account, type: :uuid, foreign_key: { on_delete: :cascade }
      t.timestamps
      t.index :created_at
    end
  end
end
