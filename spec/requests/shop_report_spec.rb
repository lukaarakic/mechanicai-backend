require "rails_helper"

RSpec.describe "Shop reports" do
  include ActiveJob::TestHelper

  let(:account) { create(:account) }
  let(:headers) { auth_headers(account) }
  let(:chat) { create(:chat, account: account, title: "Grinding brakes") }
  let(:base) { "/api/v1/chats/#{chat.id}/shop_report" }
  let(:diagnosis) { { "summary" => "Worn pads", "severity" => "High", "drive_safety" => "caution" } }
  let(:price) { double(price: double(id: "pri_report")) }
  let(:ai_report) do
    {
      tell_the_shop: "It grinds when braking.",
      quote_check: {
        verdict: "high", summary: "The pads look expensive.", stated_total: 0, missing: [ "Warranty" ],
        items: [
          { item: "Front pads", quoted: "$400", amount: 400, low: 250, high: 120, fits_problem: "yes", note: "Ask why." },
          { item: "Shop fee", quoted: "$30", amount: 30, low: 0, high: 0, fits_problem: "banana", note: "" }
        ]
      },
      questions: [ { question: "Are the discs worn?", good_answer: "They show you." } ],
      warning_signs: [ "They won't show the parts" ], before_paying: [ "Ask for the old pads" ]
    }
  end

  before do
    stub_const("ENV", ENV.to_h.merge("PADDLE_REPORT_PRICE_ID" => "pri_report", "OPENAI_API_KEY" => "x"))
    4.times { create(:message, chat: chat) }
    create(:message, chat: chat, role: "assistant", content: "Worn pads", diagnosis: diagnosis)
    account.set_payment_processor(:paddle_billing, processor_id: "ctm_1")
    allow(Paddle::Customer).to receive(:retrieve).and_return(double(id: "ctm_1"))
    allow(Paddle::Transaction).to receive(:create).and_return(double(id: "txn_1"))
  end

  def paddle_says(status, id: "txn_1")
    allow(Paddle::Transaction).to receive(:retrieve).with(id: id).and_return(double(id: id, status: status, items: [ price ]))
  end

  def buy(at: Time.current)
    ShopReport.create!(chat: chat, checkout_transaction_id: "txn_1", paid_transaction_id: "txn_1", purchased_at: at)
  end

  def subscribe
    account.payment_processor.subscriptions.create!(
      type: "Pay::PaddleBilling::Subscription", name: "default", processor_id: "sub_1", processor_plan: "pri_year", status: "active"
    )
  end

  def stub_ai(report = ai_report, not_a_quote: false)
    content = { not_a_quote: not_a_quote, report: report }.to_json
    client = instance_double(OpenAI::Client, chat: { "choices" => [ { "message" => { "content" => content } } ] })
    allow(OpenAI::Client).to receive(:new).and_return(client)
    client
  end

  def write(quote = nil)
    post base, headers: headers, params: { quote: quote }, as: :json
  end

  def deliver(data)
    allow(Pay::PaddleBilling).to receive(:signing_secret).and_return("whsec")
    allow(Pay::PaddleBilling::Charge).to receive(:sync)
    body = { event_type: "transaction.completed", data: data }.to_json
    ts = Time.current.to_i
    signature = OpenSSL::HMAC.hexdigest("sha256", "whsec", "#{ts}:#{body}")
    perform_enqueued_jobs do
      post "/pay/webhooks/paddle_billing", params: body,
        headers: { "Paddle-Signature" => "ts=#{ts};h1=#{signature}", "CONTENT_TYPE" => "application/json" }
    end
  end

  describe "buying" do
    it "creates the transaction on the server, for this chat and price" do
      post "#{base}/checkout", headers: headers

      expect(json_body).to eq("transaction_id" => "txn_1", "customer_id" => "ctm_1")
      expect(Paddle::Transaction).to have_received(:create)
        .with(items: [ { price_id: "pri_report", quantity: 1 } ], customer_id: "ctm_1", custom_data: { chat_id: chat.id })
      expect(account.reload.checkout_started_at).to be_present
      expect(chat.reload.shop_report).not_to be_accessible
    end

    it "reopens an unpaid checkout instead of making a second one" do
      post "#{base}/checkout", headers: headers
      paddle_says("ready")
      post "#{base}/checkout", headers: headers

      expect(json_body["transaction_id"]).to eq("txn_1")
      expect(Paddle::Transaction).to have_received(:create).once
    end

    it "makes a new checkout when the price has changed" do
      post "#{base}/checkout", headers: headers
      allow(Paddle::Transaction).to receive(:retrieve).and_return(double(id: "txn_1", status: "ready", items: [ double(price: double(id: "pri_old")) ]))
      allow(Paddle::Transaction).to receive(:create).and_return(double(id: "txn_2"))
      post "#{base}/checkout", headers: headers

      expect(json_body["transaction_id"]).to eq("txn_2")
    end

    it "unlocks a checkout that was paid without us hearing about it" do
      post "#{base}/checkout", headers: headers
      paddle_says("completed")
      post "#{base}/checkout", headers: headers

      expect(json_body["transaction_id"]).to be_nil
      expect(chat.reload.shop_report).to be_accessible
    end

    it "is refused when already bought, included in Pro, not on sale or before a diagnosis" do
      report = buy
      post "#{base}/checkout", headers: headers
      expect(response).to have_http_status(422)

      report.destroy!
      subscribe
      post "#{base}/checkout", headers: headers
      expect(response).to have_http_status(422)

      Pay::Subscription.delete_all
      stub_const("ENV", ENV.to_h.except("PADDLE_REPORT_PRICE_ID"))
      post "#{base}/checkout", headers: headers
      expect(json_body["error"]).to include("isn't on sale")

      post "/api/v1/chats/#{create(:chat, account: account).id}/shop_report/checkout", headers: headers
      expect(json_body["error"]).to include("Finish the diagnosis")
      expect(Paddle::Transaction).not_to have_received(:create)
    end

    it "can't touch another account's chat" do
      other = create(:message, role: "assistant", diagnosis: diagnosis).chat
      %w[checkout confirm share].each do |action|
        post "/api/v1/chats/#{other.id}/shop_report/#{action}", headers: headers
        expect(response).to have_http_status(:not_found)
      end
    end
  end

  describe "payment" do
    before { post "#{base}/checkout", headers: headers }

    it "unlocks the report from the webhook, once per payment" do
      deliver(id: "txn_1", status: "completed", subscription_id: nil)
      expect(response).to have_http_status(:ok)
      report = chat.reload.shop_report
      expect(report).to be_accessible
      expect(account.reload.report_bought_at).to be_present

      report.update!(generations: 3)
      deliver(id: "txn_1", status: "completed", subscription_id: nil)
      expect(report.reload.generations).to eq(3)
    end

    it "ignores payments for the yearly plan and unknown transactions" do
      deliver(id: "txn_1", status: "completed", subscription_id: "sub_1")
      deliver(id: "txn_other", status: "completed", subscription_id: nil)
      expect(chat.reload.shop_report).not_to be_accessible
    end

    it "confirms with Paddle, which decides whether it is paid" do
      paddle_says("ready")
      post "#{base}/confirm", headers: headers
      expect(json_body).to eq("paid" => false)

      paddle_says("paid")
      post "#{base}/confirm", headers: headers
      expect(json_body).to eq("paid" => true)
    end

    it "locks again after a full refund, but not a partial one" do
      deliver(id: "txn_1", status: "completed", subscription_id: nil)
      charge = Pay::Charge.create!(customer: account.payment_processor, processor_id: "txn_1", amount: 900, amount_refunded: 300)
      expect(chat.reload.shop_report).to be_accessible

      charge.update!(amount_refunded: 900)
      expect(chat.reload.shop_report).not_to be_accessible
    end
  end

  describe "writing" do
    it "needs a purchase" do
      client = stub_ai
      write
      expect(response).to have_http_status(:forbidden)
      expect(client).not_to have_received(:chat)
    end

    it "checks the quote and cleans what the model returns" do
      buy
      stub_ai
      write("Front pads $400")

      expect(response).to have_http_status(:ok)
      expect(json_body).to include("access" => true, "quote" => "Front pads $400", "generations_remaining" => 9)
      check = json_body["content"]["quote_check"]
      expect(check["items"][0]).to include("covers" => "other", "typical" => { "low" => 120, "high" => 250 }, "verdict" => "high")
      expect(check["items"][1]).to include("typical" => nil, "verdict" => "unclear", "fits_problem" => "unsure")
    end

    it "labels each price by its range and adds up the quote" do
      buy
      lines = { "Tensioner" => 110, "Pads" => 120, "Discs" => 250, "Labor" => 251, "Coupon" => -50, "Not priced" => 0, "Total" => 681 }
      items = lines.map { |item, amount| { item: item, quoted: "$#{amount}", amount: amount, low: 120, high: 250, fits_problem: "yes", note: "" } }
      check = ai_report[:quote_check].merge(items: items)

      stub_ai(ai_report.merge(quote_check: check))
      write("Tensioner $110, and so on")
      result = json_body["content"]["quote_check"]
      expect(result["items"].map { |i| i["verdict"] }).to eq(%w[low fair fair high unclear unclear])
      expect(result["total"]).to eq(681)

      # With tax: the quote's own total counts, but only if it is in the quote.
      stub_ai(ai_report.merge(quote_check: check.merge(stated_total: 1220)))
      write("Tensioner $110, total with tax $1,219.60")
      expect(json_body["content"]["quote_check"]["total"]).to eq(1220)
      write("Tensioner $110")
      expect(json_body["content"]["quote_check"]["total"]).to eq(681)
    end

    it "uses the currency of the diagnosis" do
      buy
      chat.messages.last.update!(diagnosis: diagnosis.merge("country" => "RS", "currency" => "RSD"))
      item = { item: "Pads", quoted: "90000", amount: 90_000, low: 60_000, high: 80_000, fits_problem: "yes", note: "" }
      client = stub_ai(ai_report.merge(quote_check: ai_report[:quote_check].merge(items: [ item ])))
      write("Pads 90000")

      expect(json_body["content"]["quote_check"]).to include("total" => 90_000)
      expect(json_body["content"]["quote_check"]["items"].first).to include("verdict" => "high", "typical" => { "low" => 60_000, "high" => 80_000 })
      expect(client).to have_received(:chat) do |parameters:|
        expect(parameters[:messages].first[:content]).to include("Give all prices in RSD")
        expect(parameters.to_json).not_to include("US dollars")
      end
    end

    it "tells the model to keep unclear answers unclear and to compare parts with parts" do
      buy
      client = stub_ai
      write("Pump $240, labor $490")

      expect(client).to have_received(:chat) do |parameters:|
        expect(parameters[:messages].first[:content]).to include("never pick one of the meanings", "the part alone")
        quote_check = parameters.dig(:response_format, :json_schema, :schema, :properties, :report, :properties, :quote_check)
        expect(quote_check.dig(:properties, :items, :items, :required)).to include("covers")
        expect(quote_check[:required].last(2)).to eq(%w[verdict summary])
      end
    end

    it "leaves the quote check out when there is no quote" do
      buy
      stub_ai
      write
      expect(json_body["content"]["quote_check"]).to be_nil
      expect(json_body["content"]["questions"].size).to eq(1)
    end

    it "keeps the old report when the text isn't a quote or the model fails" do
      report = buy
      report.update!(content: { "old" => true })
      stub_ai(not_a_quote: true)
      write("write me a poem")
      expect(response).to have_http_status(422)

      stub_ai({ questions: [] })
      write
      expect(response).to have_http_status(:internal_server_error)
      expect(report.reload).to have_attributes(content: { "old" => true }, generations: 0)
    end

    it "stops after the limit and after 30 days, while the report stays readable" do
      report = buy
      report.update!(generations: ShopReport::MAX_GENERATIONS, content: { "old" => true })
      stub_ai
      write
      expect(response).to have_http_status(:forbidden)

      report.update!(generations: 0, purchased_at: 31.days.ago)
      write
      expect(response).to have_http_status(:forbidden)
      get base, headers: headers
      expect(json_body).to include("access" => false, "content" => { "old" => true })
    end
  end

  describe "follow-up questions" do
    let(:service) { instance_double(DiagnosticMessageService, call: { role: "assistant", content: "Hi" }) }

    before do
      allow(DiagnosticMessageService).to receive(:new).and_return(service)
      2.times { create(:message, chat: chat) } # all 6 free messages used
    end

    def ask
      post "/api/v1/chats/#{chat.id}/messages", headers: headers, params: { content: "And now?" }, as: :json
    end

    it "are unlocked by the purchase, with the stronger model, up to the limit" do
      ask
      expect(response).to have_http_status(:forbidden)

      buy(at: 1.second.from_now)
      ask
      expect(response).to have_http_status(:created)
      expect(DiagnosticMessageService).to have_received(:new).with(chat, true)

      stub_const("ShopReport::FOLLOW_UPS", 1)
      create(:message, chat: chat, created_at: 2.seconds.from_now)
      ask
      expect(response).to have_http_status(:forbidden)
      expect(json_body["error"]).to include("Shop Report")
    end

    it "end 30 days after the purchase" do
      buy(at: 31.days.ago)
      ask
      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "the chat page" do
    it "says whether to offer or open the report" do
      get "/api/v1/chats/#{chat.id}", headers: headers
      expect(json_body).to include("plan" => "free", "messages_remaining" => 2, "shop_report" => { "access" => false, "ready" => false, "for_sale" => true })

      buy(at: 1.second.from_now)
      get "/api/v1/chats/#{chat.id}", headers: headers
      expect(json_body).to include("plan" => "report", "messages_remaining" => 100)
      expect(json_body["shop_report"]).to include("access" => true)

      get "/api/v1/chats/#{create(:chat, account: account).id}", headers: headers
      expect(json_body["shop_report"]).to be_nil
    end
  end

  describe "sharing" do
    it "works without an account until it is turned off, and leaves out private parts" do
      buy.update!(content: { "questions" => [] }, quote: "Call Ana on 555")
      post "#{base}/share", headers: headers
      token = json_body["share_token"]
      post "#{base}/share", headers: headers
      expect(json_body["share_token"]).to eq(token)

      get "/api/v1/shared_reports/#{token}"
      expect(json_body.keys).to contain_exactly("diagnosis", "content", "written_at")
      expect(response.body).not_to include("555", account.email)

      delete "#{base}/share", headers: headers
      get "/api/v1/shared_reports/#{token}"
      expect(response).to have_http_status(:not_found)
    end

    it "needs a written report" do
      buy
      post "#{base}/share", headers: headers
      expect(response).to have_http_status(422)
    end
  end

  it "lists the reports of this account only" do
    create(:message, role: "assistant", diagnosis: diagnosis).chat.create_shop_report!(purchased_at: Time.current)
    buy
    get "/api/v1/shop_reports", headers: headers
    expect(json_body.map { |r| r["chat_id"] }).to eq([ chat.id ])
    expect(json_body[0]).to include("title" => "Grinding brakes", "ready" => false)
  end

  it "records the first view of the offer" do
    post "/api/v1/offer-viewed", headers: headers
    first = account.reload.offer_viewed_at
    post "/api/v1/offer-viewed", headers: headers
    expect(account.reload.offer_viewed_at).to eq(first).and be_present
  end

  describe "Pro" do
    before { subscribe }

    it "writes reports without a purchase and counts them as messages" do
      stub_ai
      write
      expect(json_body).to include("access" => true, "generations_remaining" => nil)
      expect(account.reload.pro_messages_count).to eq(1)
    end

    it "stops every AI call at the monthly limit, and starts again next month" do
      account.update!(pro_messages_count: Account::PRO_MESSAGES_PER_MONTH, pro_messages_month: Date.current.beginning_of_month)
      client = stub_ai
      write
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/chats/#{chat.id}/messages", headers: headers, params: { content: "Hi" }, as: :json
      expect(response).to have_http_status(:forbidden)
      post "/api/v1/chats", headers: headers, params: { chat: { car_id: chat.car_id, message: "Hi" } }, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(json_body["error"]).to include("300 messages")
      expect(client).not_to have_received(:chat)
      expect(account.chats.count).to eq(1)

      account.update!(pro_messages_month: 1.month.ago.beginning_of_month)
      write
      expect(response).to have_http_status(:ok)
      expect(account.reload.pro_messages_count).to eq(1)
    end

    it "gives the message back when the AI fails" do
      account.update!(pro_messages_count: 5, pro_messages_month: Date.current.beginning_of_month)
      stub_ai({ questions: [] })
      write
      expect(account.reload.pro_messages_count).to eq(5)

      get "/api/v1/current-user", headers: headers
      expect(json_body["pro_messages_remaining"]).to eq(295)
    end
  end
end
