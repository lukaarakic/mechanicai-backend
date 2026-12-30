# Sells a ShopReport through Paddle. The server creates the transaction, so the
# price and the chat it pays for can't be changed in the browser.
class ShopReportPurchase
  REUSABLE = %w[draft ready].freeze
  PAID = %w[paid completed].freeze

  # Called by the Paddle webhook for every completed payment.
  def self.complete(transaction)
    return if transaction.subscription_id.present?

    report = ShopReport.find_by(checkout_transaction_id: transaction.id)
    if report
      new(report.chat).fulfil(transaction.id)
    else
      Rails.logger.error("Paid transaction #{transaction.id} matches no shop report")
    end
  end

  def initialize(chat)
    @chat = chat
  end

  # The Paddle transaction to pay, or nil when it turns out to be paid already.
  # The lock and the reuse make sure two clicks or tabs can't be paid twice.
  def start(customer_id)
    report = ShopReport.create_or_find_by!(chat: @chat)
    report.with_lock do
      current = open_transaction(report)
      if current && PAID.include?(current.status)
        fulfil(current.id)
        next
      end
      next current.id if current && REUSABLE.include?(current.status) && current.items.first.price.id == ShopReport.price_id

      transaction = Paddle::Transaction.create(
        items: [ { price_id: ShopReport.price_id, quantity: 1 } ],
        customer_id: customer_id,
        custom_data: { chat_id: @chat.id }
      )
      report.update!(checkout_transaction_id: transaction.id)
      transaction.id
    end
  end

  # Asks Paddle directly, so the buyer doesn't have to wait for the webhook.
  def confirm
    report = @chat.shop_report or return false
    transaction = open_transaction(report)
    fulfil(transaction.id) if transaction && PAID.include?(transaction.status)
    report.reload.purchase_active?
  end

  # Safe to call again for the same payment.
  def fulfil(transaction_id)
    report = ShopReport.find_by!(chat: @chat)
    report.with_lock do
      next if report.paid_transaction_id == transaction_id

      now = Time.current
      report.update!(paid_transaction_id: transaction_id, purchased_at: now, generations: 0)
      Account.where(id: @chat.account_id, report_bought_at: nil).update_all(report_bought_at: now)
    end
  end

  private

  # The checkout that was started but isn't known to be paid.
  def open_transaction(report)
    id = report.checkout_transaction_id
    Paddle::Transaction.retrieve(id: id) if id && id != report.paid_transaction_id
  end
end
