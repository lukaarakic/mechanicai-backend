# Counts how far the accounts created in a period got, from signup to payment,
# grouped by the page they signed up from. Each stage counts accounts, not
# events. Closed accounts are left out because their diagnostics are deleted.
class SignupFunnel
  STAGES = %i[signed_up verified diagnosed upgrade_clicked paid].freeze
  UNKNOWN_PATH = "(unknown)".freeze

  # since: nil also includes accounts from before signup dates were recorded.
  def initialize(since: nil)
    @accounts = Account.where.not(status: :closed)
    @accounts = @accounts.where(created_at: since..) if since
  end

  def totals
    scopes.transform_values(&:count)
  end

  # { "/codes/p0420" => { signed_up: 3, verified: 2, ... } }, busiest page first.
  def by_path
    counts = scopes.transform_values { |scope| scope.group(:signup_path).count }
    counts[:signed_up].sort_by { |path, count| [ -count, path.to_s ] }.to_h do |path, _|
      [ path || UNKNOWN_PATH, STAGES.index_with { |stage| counts[stage].fetch(path, 0) } ]
    end
  end

  private

  def scopes
    {
      signed_up: @accounts,
      verified: @accounts.where(status: :verified),
      diagnosed: @accounts.where(id: Chat.joins(:messages).where.not(messages: { diagnosis: nil }).select(:account_id)),
      upgrade_clicked: @accounts.where.not(checkout_started_at: nil),
      paid: @accounts.where(id: paid_account_ids)
    }
  end

  def paid_account_ids
    Pay::Customer.where(owner_type: "Account", id: Pay::Charge.select(:customer_id)).select(:owner_id)
  end
end
