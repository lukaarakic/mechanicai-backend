class ApplicationRecord < ActiveRecord::Base
  primary_abstract_class

  # Takes a named lock that outlives this transaction, false if it is taken.
  # Solid Cache's unless_exist lets parallel requests both write a new key, so
  # the row lock makes them take turns.
  def take_cache_lock(key, expires_in:)
    with_lock { Rails.cache.write(key, true, unless_exist: true, expires_in: expires_in) }
  end
end
