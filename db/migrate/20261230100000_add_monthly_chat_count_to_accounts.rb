# Counts chats as they are started, so deleting a chat (or its car) no longer
# gives a free account its monthly chat back.
class AddMonthlyChatCountToAccounts < ActiveRecord::Migration[8.1]
  def up
    add_column :accounts, :monthly_chats_count, :integer, null: false, default: 0
    add_column :accounts, :monthly_chats_month, :date

    execute <<~SQL.squish
      UPDATE accounts
      SET monthly_chats_count = started.total,
          monthly_chats_month = date_trunc('month', now() AT TIME ZONE 'UTC')::date
      FROM (
        SELECT account_id, COUNT(*) AS total
        FROM chats
        WHERE created_at >= date_trunc('month', now() AT TIME ZONE 'UTC')
        GROUP BY account_id
      ) AS started
      WHERE started.account_id = accounts.id
    SQL
  end

  def down
    remove_column :accounts, :monthly_chats_month
    remove_column :accounts, :monthly_chats_count
  end
end
