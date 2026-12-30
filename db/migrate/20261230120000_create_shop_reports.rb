class CreateShopReports < ActiveRecord::Migration[8.1]
  def change
    create_table :shop_reports, id: :uuid do |t|
      t.references :chat, type: :uuid, null: false, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :checkout_transaction_id, index: { unique: true }
      t.string :paid_transaction_id
      t.datetime :purchased_at
      t.text :quote
      t.jsonb :content
      t.integer :generations, null: false, default: 0
      t.string :share_token, index: { unique: true }
      t.timestamps
    end

    change_table :accounts, bulk: true do |t|
      t.datetime :offer_viewed_at
      t.datetime :report_bought_at
      t.integer :pro_messages_count, null: false, default: 0
      t.date :pro_messages_month
    end
  end
end
