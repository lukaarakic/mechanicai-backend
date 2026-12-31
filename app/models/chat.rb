class Chat < ApplicationRecord
  CATEGORIES = %w[
    SUSPENSION ENGINE BRAKES TRANSMISSION STEERING BATTERY FUEL_SYSTEM
    COOLING ELECTRICAL EXHAUST TIRES SENSORS UNKNOWN
  ].freeze
  TITLE_MAX_LENGTH = 100

  # Free plan: 3 answers to the diagnostic questions, the message that gets the
  # diagnosis, and 2 follow-ups.
  FREE_USER_MESSAGES_PER_CHAT = 6
  # Pro users see how many messages are left this month from here on.
  PRO_LOW_MESSAGES = 20

  belongs_to :car
  belongs_to :account
  has_many :messages, -> { order(:created_at) }, dependent: :destroy
  has_one :shop_report, dependent: :destroy

  validates :category, inclusion: { in: CATEGORIES }, allow_nil: true
  validates :title, length: { maximum: TITLE_MAX_LENGTH }
  validate :car_belongs_to_account

  delegate :distance_unit, to: :account

  after_create { account.count_chat! }

  def user_message_count
    messages.where(role: "user").count
  end

  def free_messages_remaining
    [ FREE_USER_MESSAGES_PER_CHAT - user_message_count, 0 ].max
  end

  # Pro, or a Shop Report bought for this chat: the stronger model and more questions.
  def paid? = account.subscribed? || report_bought?

  # nil when nothing in sight limits this chat.
  def messages_remaining
    if account.subscribed?
      left = account.pro_messages_remaining
      left if left <= PRO_LOW_MESSAGES
    elsif report_bought?
      shop_report.follow_ups_remaining
    else
      free_messages_remaining
    end
  end

  def plan
    return "pro" if account.subscribed?

    report_bought? ? "report" : "free"
  end

  def diagnosis
    messages.where.not(diagnosis: nil).pick(:diagnosis)
  end

  # Fixed by the diagnosis, so later answers and the Shop Report use its currency
  # even if the user picks another country.
  def price_region
    PriceRegion.new((report = diagnosis) ? report["country"] : account.country)
  end

  private

  def report_bought? = shop_report&.purchase_active? || false

  def car_belongs_to_account
    return if car.blank? || account.blank?
    return if car.account_id == account_id

    errors.add(:car_id, "must belong to the current account")
  end
end
