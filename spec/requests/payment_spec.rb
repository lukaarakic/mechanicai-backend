require "rails_helper"

RSpec.describe "Payments" do
  let(:account) { create(:account) }
  let(:headers) { auth_headers(account) }
  let(:base) { "/api/v1/accounts/#{account.id}/payment" }
  let(:customer) do
    account.set_payment_processor(:paddle_billing, processor_id: "ctm_1")
    account.payment_processor
  end

  def subscription(status, id: "sub_1", **attributes)
    customer.subscriptions.create!(
      type: "Pay::PaddleBilling::Subscription", name: "default", processor_id: id,
      processor_plan: "pri_1", status: status, **attributes
    )
  end

  def stub_cancel(status:, effective_at: nil)
    change = effective_at && Paddle::Object.new("effective_at" => effective_at)
    allow(Paddle::Subscription).to receive(:cancel)
      .and_return(double(status: status, scheduled_change: change))
  end

  describe "GET subscription" do
    it "is not subscribed before buying" do
      get "#{base}/subscription", headers: headers

      expect(response).to have_http_status(:ok)
      expect(json_body).to eq("subscribed" => false)
    end

    it "shows a paying customer when the plan renews" do
      renews_at = 1.year.from_now.change(usec: 0)
      subscription("active", current_period_end: renews_at)
      get "#{base}/subscription", headers: headers

      expect(json_body).to include("subscribed" => true, "status" => "active", "cancel_at_period_end" => false)
      expect(Time.zone.parse(json_body["renews_at"])).to eq(renews_at)
    end

    it "keeps a cancelled plan on until the paid year ends" do
      ends_at = 3.months.from_now
      subscription("active", current_period_end: ends_at, ends_at: ends_at)
      get "#{base}/subscription", headers: headers
      expect(json_body).to include("subscribed" => true, "cancel_at_period_end" => true)

      travel_to(ends_at + 1.minute)
      get "#{base}/subscription", headers: headers
      expect(json_body).to eq("subscribed" => false)
    end

    it "returns 500, not a free plan, when the status can't be read" do
      headers
      allow_any_instance_of(Account).to receive(:payment_processor).and_raise(StandardError, "down")
      get "#{base}/subscription", headers: headers

      expect(response).to have_http_status(:internal_server_error)
      expect(json_body).to eq("error" => "Unable to fetch subscription status")
    end

    it "reports a failed renewal with a link to update the payment method" do
      subscription("past_due")
      urls = double(update_payment_method: "https://pay.example/update")
      allow(Paddle::Subscription).to receive(:retrieve).and_return(double(management_urls: urls))
      get "#{base}/subscription", headers: headers

      expect(json_body).to eq("subscribed" => false, "status" => "past_due", "update_payment_url" => "https://pay.example/update")
    end

    it "still reports it when Paddle gives no link" do
      subscription("past_due")
      allow(Paddle::Subscription).to receive(:retrieve).and_raise(StandardError, "down")
      get "#{base}/subscription", headers: headers

      expect(json_body).to include("status" => "past_due", "update_payment_url" => nil)
    end
  end

  describe "POST subscribe" do
    it "returns the Paddle customer" do
      customer
      allow(Paddle::Customer).to receive(:retrieve).and_return(double(id: "ctm_1"))
      post "#{base}/subscribe", headers: headers

      expect(json_body).to eq("customer_id" => "ctm_1")
    end

    it "refuses a second subscription while one is active or past due" do
      sub = subscription("active")
      post "#{base}/subscribe", headers: headers
      expect(response).to have_http_status(422)

      sub.update!(status: "past_due")
      post "#{base}/subscribe", headers: headers
      expect(response).to have_http_status(422)
      expect(json_body["error"]).to include("payment didn't go through")
    end

    it "works for someone who closed their account and signed up again" do
      old = create(:account, email: "back@example.com", status: 3)
      old.set_payment_processor(:paddle_billing, processor_id: "ctm_9")
      account.update_columns(email: "back@example.com")
      allow(Paddle::Customer).to receive(:list).and_return(double(data: [ double(id: "ctm_9") ]))

      post "#{base}/subscribe", headers: headers

      expect(json_body).to eq("customer_id" => "ctm_9")
    end
  end

  describe "the first upgrade click" do
    it "is recorded once, even when Paddle fails" do
      allow(Paddle::Customer).to receive(:list).and_raise(StandardError, "down")

      post "#{base}/subscribe", headers: headers
      expect(response).to have_http_status(:internal_server_error)
      first_click = account.reload.checkout_started_at
      expect(first_click).to be_present

      post "#{base}/subscribe", headers: headers
      expect(account.reload.checkout_started_at).to eq(first_click)
    end
  end

  describe "POST cancel" do
    it "cancels an active subscription at the end of the period" do
      subscription("active")
      stub_cancel(status: "active", effective_at: 2.weeks.from_now.iso8601)
      post "#{base}/cancel", headers: headers

      expect(response).to have_http_status(:ok)
      expect(Paddle::Subscription).to have_received(:cancel).with(id: "sub_1", effective_from: "next_billing_period")
    end

    it "ends a past due subscription right away" do
      subscription("past_due")
      stub_cancel(status: "canceled")
      post "#{base}/cancel", headers: headers

      expect(response).to have_http_status(:ok)
      expect(Paddle::Subscription).to have_received(:cancel).with(id: "sub_1", effective_from: "immediately")
    end

    it "says so when Paddle can't cancel, and keeps the plan" do
      sub = subscription("active")
      allow(Paddle::Subscription).to receive(:cancel).and_raise(StandardError, "down")
      post "#{base}/cancel", headers: headers

      expect(response).to have_http_status(:internal_server_error)
      expect(json_body["error"]).to start_with("Unable to cancel your subscription")
      expect(sub.reload).to have_attributes(status: "active", ends_at: nil)
    end

    it "returns 422 with nothing to cancel" do
      subscription("canceled", ends_at: 1.day.ago)
      post "#{base}/cancel", headers: headers
      expect(response).to have_http_status(422)
    end

    it "ignores the account id in the URL" do
      subscription("active")
      stub_cancel(status: "canceled")
      other = create(:account)
      other_headers = begin
        post "/api/v1/login", params: { email: other.email, password: "password" }, as: :json
        { "Authorization" => response.headers["Authorization"] }
      end

      post "#{base}/cancel", headers: other_headers

      expect(response).to have_http_status(422)
      expect(Paddle::Subscription).not_to have_received(:cancel)
    end
  end

  describe "closing the account" do
    it "ends every subscription Paddle could still charge" do
      %w[active past_due paused].each { |status| subscription(status, id: "sub_#{status}") }
      subscription("canceled", id: "sub_old", ends_at: 1.day.ago)
      stub_cancel(status: "canceled")

      post "/api/v1/close-account", headers: headers, params: { password: "password" }, as: :json

      expect(response).to have_http_status(:ok)
      %w[active past_due paused].each do |status|
        expect(Paddle::Subscription).to have_received(:cancel).with(id: "sub_#{status}", effective_from: "immediately")
      end
      expect(Paddle::Subscription).to have_received(:cancel).exactly(3).times
    end
  end

  describe "Paddle webhook" do
    let(:event) do
      {
        event_type: "subscription.created",
        data: {
          id: "sub_new", status: "active", customer_id: "ctm_1", canceled_at: nil, paused_at: nil,
          current_billing_period: { starts_at: Time.current.iso8601, ends_at: 1.month.from_now.iso8601 },
          items: [ { quantity: 1, price: { id: "pri_1", custom_data: nil } } ],
          scheduled_change: nil, management_urls: nil, custom_data: nil
        }
      }
    end

    include ActiveJob::TestHelper

    before { allow(Pay::PaddleBilling).to receive(:signing_secret).and_return("whsec") }

    def deliver(body, secret: "whsec")
      ts = Time.current.to_i
      signature = OpenSSL::HMAC.hexdigest("sha256", secret, "#{ts}:#{body}")
      perform_enqueued_jobs do
        post "/pay/webhooks/paddle_billing", params: body,
          headers: { "Paddle-Signature" => "ts=#{ts};h1=#{signature}", "CONTENT_TYPE" => "application/json" }
      end
    end

    it "turns on Pro for the paying account" do
      customer
      deliver(event.to_json)

      expect(response).to have_http_status(:ok)
      get "/api/v1/current-user", headers: headers
      expect(json_body["subscribed"]).to be(true)
    end

    it "rejects an event with a bad signature" do
      customer
      deliver(event.to_json, secret: "guess")

      expect(response).to have_http_status(:bad_request)
      expect(customer.subscriptions).to be_empty
    end
  end
end
