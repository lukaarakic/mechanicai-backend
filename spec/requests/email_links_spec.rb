require "rails_helper"

RSpec.describe "Emailed links" do
  include ActiveJob::TestHelper

  before { stub_const("ENV", ENV.to_h.merge("FRONTEND_URL" => "https://dashclue.test")) }

  def emailed_key(page)
    # Works for a plain-text email and for one with an HTML version as well.
    email = ActionMailer::Base.deliveries.last
    body = (email.text_part || email).decoded
    body[%r{https://dashclue\.test/#{page}\?key=(\S+)}, 1]
  end

  def post_json(path, params)
    perform_enqueued_jobs { post "/api/v1/#{path}", params: params, as: :json }
    expect(response).to have_http_status(:ok)
  end

  it "verifies a new account and lets it log in" do
    post_json("register", email: "new@example.com", password: "password-123", "password-confirm": "password-123")
    post_json("verify-account", key: emailed_key("verify"))
    post_json("login", email: "new@example.com", password: "password-123")
  end

  it "resets a password, once per link" do
    account = create(:account)
    post_json("reset-password-request", email: account.email)
    key = emailed_key("reset-password")
    reset = { key: key, password: "new-password-1", "password-confirm": "new-password-1" }
    post_json("reset-password", reset)
    post_json("login", email: account.email, password: "new-password-1")

    post "/api/v1/reset-password", params: reset, as: :json
    expect(response).to have_http_status(:unauthorized)
  end
end
