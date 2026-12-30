# The paid report for one diagnosed chat: a check of the shop's quote and what
# to ask before paying. Bought once, or included in Pro. The purchase also
# unlocks follow-up questions in the chat (see Chat#messages_remaining).
class ShopReport < ApplicationRecord
  ACCESS_PERIOD = 30.days
  FOLLOW_UPS = 100
  # How often one purchase can (re)write the report, e.g. for a second quote.
  MAX_GENERATIONS = 10
  QUOTE_MAX_LENGTH = 4000

  belongs_to :chat

  validates :quote, length: { maximum: QUOTE_MAX_LENGTH }

  scope :opened, -> { where.not(purchased_at: nil).or(where.not(content: nil)) }

  def self.price_id = ENV["PADDLE_REPORT_PRICE_ID"].presence
  def self.for_sale? = price_id.present?

  def accessible? = chat.account.subscribed? || purchase_active?

  def purchase_active? = purchased_at.present? && expires_at.future? && !refunded?

  def expires_at = purchased_at && purchased_at + ACCESS_PERIOD

  def follow_ups_remaining
    used = chat.messages.where(role: "user", created_at: purchased_at..).count
    [ FOLLOW_UPS - used, 0 ].max
  end

  def generations_remaining = [ MAX_GENERATIONS - generations, 0 ].max

  # Makes the report readable by anyone with the link.
  def share!
    update!(share_token: SecureRandom.urlsafe_base64(24)) if share_token.nil?
    share_token
  end

  private

  def refunded?
    charge = Pay::Charge.find_by(processor_id: paid_transaction_id)
    charge.present? && charge.amount_refunded.to_i >= charge.amount
  end
end
