class AddCountryForRepairPrices < ActiveRecord::Migration[8.1]
  def change
    # ISO code, only set when the user picks one. Without it, prices are for the US.
    add_column :accounts, :country, :string, limit: 2
    add_column :guest_chats, :country, :string, limit: 2
  end
end
