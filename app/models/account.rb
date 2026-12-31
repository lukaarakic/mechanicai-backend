class Account < ApplicationRecord
  include Rodauth::Rails.model
  enum :status, { unverified: 1, verified: 2, closed: 3 }
  pay_customer default_payment_processor: :paddle_billing
  has_many :chats, dependent: :destroy
  has_many :cars, dependent: :destroy
  has_many :guest_chats, dependent: :destroy

  # Avatars are generated client-side; only accept the avatar service we render.
  AVATAR_URL_FORMAT = %r{\Ahttps://api\.dicebear\.com/9\.x/[a-z-]+/svg\?seed=[A-Za-z0-9]{1,64}\z}

  DISTANCE_UNITS = %w[km mi].freeze

  # Optional, for local repair prices (see PriceRegion).
  normalizes :country, with: ->(value) { value.presence }
  validates :country, inclusion: { in: PriceRegion::COUNTRIES.keys }, allow_nil: true

  # Postgres can't store null bytes.
  normalizes :first_name, :last_name, with: ->(value) { value.delete("\u0000") }

  validates :first_name, :last_name, length: { maximum: 64 }
  validates :distance_unit, inclusion: { in: DISTANCE_UNITS }
  validates :avatar, format: { with: AVATAR_URL_FORMAT }, allow_blank: true

  # A page path on our own site, without query string.
  SIGNUP_PATH_FORMAT = %r{\A/[a-z0-9/-]{0,99}\z}

  FREE_CHATS_PER_MONTH = 3
  # Fair-use limit on Pro. The frontend names it too (PRO_MESSAGES_PER_MONTH in app/lib/site.ts).
  PRO_MESSAGES_PER_MONTH = Integer(ENV.fetch("PRO_MESSAGES_PER_MONTH", 300))

  class MonthlyLimitError < StandardError
    def initialize(message = "You've used your #{PRO_MESSAGES_PER_MONTH} messages for this month. They reset on the 1st.") = super
  end

  def subscribed?
    payment_processor.subscribed?
  end

  def free_chats_remaining
    [ FREE_CHATS_PER_MONTH - chats_started_this_month, 0 ].max
  end

  def chats_started_this_month
    monthly_chats_month == current_month ? monthly_chats_count : 0
  end

  # Kept as a counter rather than counting rows, so deleting a chat or its car
  # doesn't hand the free chat back.
  def count_chat!
    self.class.where(id: id).update_all([ <<~SQL.squish, { month: current_month } ])
      monthly_chats_count = CASE WHEN monthly_chats_month = :month THEN monthly_chats_count + 1 ELSE 1 END,
      monthly_chats_month = :month
    SQL
    reload
  end

  # For a chat that never got an answer (failed or off-topic first message).
  def uncount_chat!
    self.class.where(id: id, monthly_chats_month: current_month)
      .update_all("monthly_chats_count = GREATEST(monthly_chats_count - 1, 0)")
    reload
  end

  def pro_messages_remaining
    used = pro_messages_month == current_month ? pro_messages_count : 0
    [ PRO_MESSAGES_PER_MONTH - used, 0 ].max
  end

  # Runs the block, which asks the AI once, and counts it against Pro's monthly
  # limit. Counted before asking, so parallel requests can't pass the limit, and
  # given back when it fails. Without Pro it just runs the block.
  def count_pro_message
    return yield unless subscribed?

    month = current_month
    taken = self.class.where(id: id)
      .where("pro_messages_month IS DISTINCT FROM :month OR pro_messages_count < :limit", month: month, limit: PRO_MESSAGES_PER_MONTH)
      .update_all([ <<~SQL.squish, { month: month } ])
        pro_messages_count = CASE WHEN pro_messages_month = :month THEN pro_messages_count + 1 ELSE 1 END,
        pro_messages_month = :month
      SQL
    raise MonthlyLimitError if taken.zero?

    begin
      yield
    rescue StandardError
      self.class.where(id: id, pro_messages_month: month).update_all("pro_messages_count = GREATEST(pro_messages_count - 1, 0)")
      raise
    end
  end

  # Saves when something first happened, for SignupFunnel.
  def record_first(column)
    update_columns(column => Time.current) if self[column].nil?
  end

  # The payment processor with its Paddle customer, which checkout needs.
  def paddle_customer!
    release_customer_of_closed_accounts unless payment_processor.processor_id?
    payment_processor.api_record
    payment_processor
  end

  private

  # Paddle has one customer per email. Someone who closed their account and
  # signed up again gets the same one, which their old account still holds.
  def release_customer_of_closed_accounts
    closed = self.class.closed.where(email: email).select(:id)
    Pay::Customer.where(processor: "paddle_billing", owner_type: "Account", owner_id: closed)
      .update_all(processor_id: nil)
  end

  def current_month
    Time.current.to_date.beginning_of_month
  end
end
