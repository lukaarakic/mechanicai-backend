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

  validates :first_name, :last_name, length: { maximum: 64 }
  validates :distance_unit, inclusion: { in: DISTANCE_UNITS }
  validates :avatar, format: { with: AVATAR_URL_FORMAT }, allow_blank: true

  # A page path on our own site, without query string.
  SIGNUP_PATH_FORMAT = %r{\A/[a-z0-9/-]{0,99}\z}

  FREE_CHATS_PER_MONTH = 3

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

  private

  def current_month
    Time.current.to_date.beginning_of_month
  end
end
