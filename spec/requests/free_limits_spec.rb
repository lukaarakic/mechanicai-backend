require "rails_helper"

RSpec.describe "Free plan limits" do
  let(:account) { create(:account) }
  let(:car) { create(:car, account: account) }
  let(:headers) { auth_headers(account) }
  let(:service) { instance_double(DiagnosticMessageService, call: { role: "assistant", content: "Hi" }) }

  before { allow(DiagnosticMessageService).to receive(:new).and_return(service) }

  def start_chat(car_id = car.id)
    post "/api/v1/chats", headers: headers, params: { chat: { car_id: car_id, message: "Squeaky brakes" } }
  end

  it "does not give the chat back when it is deleted" do
    Account::FREE_CHATS_PER_MONTH.times do
      start_chat
      expect(response).to have_http_status(:created)
      delete "/api/v1/chats/#{json_body['chat']['id']}", headers: headers
    end

    start_chat
    expect(response).to have_http_status(:forbidden)
  end

  it "does not give the chats back when the car is deleted" do
    create_list(:chat, Account::FREE_CHATS_PER_MONTH, account: account, car: car)
    delete "/api/v1/cars/#{car.id}", headers: headers

    start_chat(create(:car, account: account).id)
    expect(response).to have_http_status(:forbidden)
  end

  it "does not count a first message that failed" do
    allow(service).to receive(:call).and_raise(Faraday::TimeoutError)
    start_chat

    expect(account.reload.free_chats_remaining).to eq(Account::FREE_CHATS_PER_MONTH)
  end

  it "starts over in a new month" do
    create_list(:chat, Account::FREE_CHATS_PER_MONTH, account: account, car: car)
    expect(account.reload.free_chats_remaining).to eq(0)

    travel_to(1.month.from_now) do
      expect(account.free_chats_remaining).to eq(Account::FREE_CHATS_PER_MONTH)
      create(:chat, account: account, car: car)
      expect(account.reload.free_chats_remaining).to eq(Account::FREE_CHATS_PER_MONTH - 1)
    end
  end

  it "allows one car" do
    car_params = { car: { make: "Fiat", model: "Punto", year: 2005, size: 1242, power: 60 } }
    post "/api/v1/cars", headers: headers, params: car_params
    expect(response).to have_http_status(:created)

    post "/api/v1/cars", headers: headers, params: car_params
    expect(response).to have_http_status(422)
    expect(account.cars.count).to eq(1)
  end

  describe "sending messages" do
    let(:chat) { create(:chat, account: account, car: car) }

    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    def send_message(content = "Yes")
      post "/api/v1/chats/#{chat.id}/messages", headers: headers, params: { content: content }, as: :json
    end

    it "rejects a second message while the first is being answered" do
      Rails.cache.write("chat-reply/#{chat.id}", true)
      send_message

      expect(response).to have_http_status(:conflict)
      expect(service).not_to have_received(:call)
    end

    it "accepts the next message once the reply is done, even after a failure" do
      allow(service).to receive(:call).and_raise(StandardError)
      send_message
      expect(response).to have_http_status(:internal_server_error)

      allow(service).to receive(:call).and_return({ role: "assistant", content: "Hi" })
      send_message
      expect(response).to have_http_status(:created)
    end

    it "drops null bytes before asking the model" do
      send_message("It\u0000 squeaks")
      expect(service).to have_received(:call).with("It squeaks")
    end
  end
end
