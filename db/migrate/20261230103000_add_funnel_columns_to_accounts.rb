class AddFunnelColumnsToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_column :accounts, :signup_path, :string, limit: 100
    add_column :accounts, :checkout_started_at, :datetime
    # Added without a default first, so accounts that already exist keep NULL
    # (unknown) instead of all appearing to have signed up today.
    add_column :accounts, :created_at, :datetime
    change_column_default :accounts, :created_at, from: nil, to: -> { "CURRENT_TIMESTAMP" }
  end
end
