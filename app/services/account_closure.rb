# Cleans up billing and personal data when a user closes their account.
class AccountClosure
  def initialize(account)
    @account = account
  end

  # Ends every subscription Paddle could still charge for, not only an active
  # one: a past due subscription is retried and a paused one can resume.
  def cancel_billing!
    processor = @account.payment_processor
    return unless processor

    processor.subscriptions.where.not(status: "canceled").find_each(&:cancel_now!)
  end

  # The account row stays (status = closed) so billing records keep their
  # owner, but everything the user entered is removed.
  def scrub_data!
    @account.chats.destroy_all
    @account.cars.destroy_all
    @account.guest_chats.destroy_all
    @account.update_columns(first_name: nil, last_name: nil, avatar: nil, country: nil)
  end
end
