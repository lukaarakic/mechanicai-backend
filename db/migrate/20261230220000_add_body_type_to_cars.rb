class AddBodyTypeToCars < ActiveRecord::Migration[8.1]
  def change
    # Only set when the owner picks one; the frontend guesses from the model otherwise.
    add_column :cars, :body_type, :string
  end
end
