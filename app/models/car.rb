class Car < ApplicationRecord
  # Which drawing the garage shows. nil means the owner hasn't picked one, and
  # the frontend guesses from the make and model.
  BODY_TYPES = %w[hatchback sedan wagon suv pickup coupe convertible van].freeze

  belongs_to :account
  has_many :chats, dependent: :destroy

  # Postgres can't store null bytes.
  normalizes :make, :model, with: ->(value) { value.delete("\u0000") }

  validates :make,  presence: true, length: { maximum: 50 }
  validates :model, presence: true, length: { maximum: 50 }
  validates :year,  presence: true, numericality: { only_integer: true, greater_than: 1885, less_than_or_equal_to: ->(_) { Date.current.year + 1 } }
  # Optional: electric cars have no engine size, and many owners know neither.
  validates :size,  allow_nil: true, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 10_000 }
  validates :power, allow_nil: true, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 2_000 }
  validates :body_type, inclusion: { in: BODY_TYPES }, allow_nil: true
end
