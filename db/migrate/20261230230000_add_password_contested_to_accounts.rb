class AddPasswordContestedToAccounts < ActiveRecord::Migration[8.1]
  def change
    # Two signups used this unverified address with different passwords, so the
    # owner chooses the password when verifying (see RodauthMain).
    add_column :accounts, :password_contested, :boolean, default: false, null: false
  end
end
