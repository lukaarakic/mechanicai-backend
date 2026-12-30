class Api::V1::PaymentController < ApplicationController
  def subscription_status
    processor = current_account.payment_processor

    if processor.subscribed?
      subscription = processor.subscription
      render json: {
        subscribed: true,
        status: subscription.status,
        plan: subscription.name,
        renews_at: subscription.current_period_end,
        cancel_at_period_end: subscription.ends_at.present?
      }
    elsif (past_due = processor.subscriptions.past_due.last)
      render json: { subscribed: false, status: past_due.status, update_payment_url: update_payment_url(past_due) }
    else
      render json: { subscribed: false }
    end
  rescue StandardError => e
    Rails.logger.error("Payment status failed for account=#{rodauth.account_id}: #{e.class} #{e.message}")
    render json: { error: "Unable to fetch subscription status" }, status: :internal_server_error
  end

  def subscribe
    # First click on "Upgrade", counted even if Paddle then fails (see SignupFunnel).
    current_account.update_columns(checkout_started_at: Time.current) if current_account.checkout_started_at.nil?

    processor = current_account.payment_processor

    if processor.subscribed?
      return render json: { error: "Already Subscribed" }, status: :unprocessable_entity
    end

    # Paddle keeps retrying the card on a past due subscription, so a second
    # one would bill the user twice.
    if processor.subscriptions.past_due.exists?
      return render json: { error: "Your last payment didn't go through. Update your card using the link in Paddle's email, or contact support." }, status: :unprocessable_entity
    end

    release_customer_of_closed_accounts unless processor.processor_id?
    processor.api_record

    render json: { customer_id: processor.processor_id }
  rescue StandardError => e
    Rails.logger.error("Payment subscribe failed for account=#{rodauth.account_id}: #{e.class} #{e.message}")
    render json: { error: "Unable to start subscription" }, status: :internal_server_error
  end

  def cancel
    subscriptions = current_account.payment_processor.subscriptions
    subscription = subscriptions.active.last || subscriptions.past_due.last
    if subscription.nil?
      return render json: { error: "No active subscription to cancel" }, status: :unprocessable_entity
    end

    # A past due subscription has no paid time left, so stop the retries now.
    subscription.past_due? ? subscription.cancel_now! : subscription.cancel
    render json: { success: true }
  rescue StandardError => e
    Rails.logger.error("Payment cancel failed for account=#{rodauth.account_id}: #{e.class} #{e.message}")
    render json: { error: "Unable to cancel your subscription right now. Please try again or contact support." }, status: :internal_server_error
  end

  private

  # Fetched fresh because webhooks don't carry Paddle's management links. Without
  # one the page still explains the problem and points to support.
  def update_payment_url(subscription)
    subscription.api_record.management_urls&.update_payment_method
  rescue StandardError => e
    Rails.logger.warn("Payment update link failed for account=#{rodauth.account_id}: #{e.class} #{e.message}")
    nil
  end

  # Paddle has one customer per email. Someone who closed their account and
  # signed up again gets the same one, which their old account still holds.
  def release_customer_of_closed_accounts
    closed = Account.closed.where(email: current_account.email).select(:id)
    Pay::Customer.where(processor: "paddle_billing", owner_type: "Account", owner_id: closed)
      .update_all(processor_id: nil)
  end
end
