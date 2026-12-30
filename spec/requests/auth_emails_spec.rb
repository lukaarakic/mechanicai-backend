require "rails_helper"

RSpec.describe "Auth emails", type: :request do
  include ActiveJob::TestHelper

  before { stub_const("ENV", ENV.to_h.merge("FRONTEND_URL" => "https://dashclue.test")) }

  def post_json(path, params)
    perform_enqueued_jobs { post "/api/v1/#{path}", params: params, as: :json }
    expect(response).to have_http_status(:ok)
  end

  # Every link in the email must be the same working link.
  def link_in(email, page)
    html = email.html_part.decoded
    links = Nokogiri::HTML5(html).css("a").flat_map { |a| [ a["href"], a.text ] }.grep(/\Ahttps:/)
    links << email.text_part.decoded[/^https:\S+$/]

    expect(links.size).to eq(4)
    expect(links.uniq).to contain_exactly(a_string_starting_with("https://dashclue.test/#{page}?key="))
    links.first
  end

  def register
    post_json("register", email: "new@example.com", password: "password-123", "password-confirm": "password-123")
    ActionMailer::Base.deliveries.last
  end

  it "sends a verification email whose link works" do
    email = register

    expect(email).to have_attributes(
      to: [ "new@example.com" ], from: [ "noreply@dashclue.com" ], subject: "Verify your email for DashClue"
    )
    post_json("verify-account", key: link_in(email, "verify").split("key=").last)
  end

  it "sends a password reset email whose link works" do
    account = create(:account)
    post_json("reset-password-request", email: account.email)
    email = ActionMailer::Base.deliveries.last

    expect(email).to have_attributes(
      to: [ account.email ], from: [ "noreply@dashclue.com" ], subject: "Reset your DashClue password"
    )
    key = link_in(email, "reset-password").split("key=").last
    post_json("reset-password", key: key, password: "new-password-1", "password-confirm": "new-password-1")
  end

  it "keeps the recipient and the link out of the job logs" do
    log = StringIO.new
    allow(ActiveJob::Base).to receive(:logger).and_return(ActiveSupport::TaggedLogging.new(Logger.new(log)))
    register

    expect(log.string).to include("MailDeliveryJob")
    expect(log.string).not_to match(/new@example\.com|key=/)
  end
end
