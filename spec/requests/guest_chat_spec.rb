require 'rails_helper'

RSpec.describe 'Guest chat', type: :request do
  let(:client) { instance_double(OpenAI::Client) }
  let(:car) { { make: 'Honda', model: 'Civic', year: 2015, size: 1800, power: 140 } }
  let(:account) { create(:account) }
  let(:diagnosis) do
    {
      summary: 'Worn pads', severity: 'Moderate', drive_safety: 'safe', safety_note: 'Get it checked.',
      causes: [ { name: 'Worn brake pads', likelihood: 'High', detail: 'Squeal.', check: 'Look.' },
                { name: 'Glazed rotors', likelihood: 'Low', detail: 'Heat.', check: 'Look.' } ],
      diy: { verdict: 'yes', difficulty: 'Moderate', summary: 'Jack needed.', steps: [ 'Swap pads' ] },
      costs: [ { repair: 'Pads', low: 150, high: 300, note: 'parts' } ], cost_note: 'Varies.'
    }
  end

  def ai(hash) = { 'choices' => [ { 'message' => { 'content' => hash.to_json } } ] }

  before do
    stub_const('ENV', ENV.to_h.merge('OPENAI_API_KEY' => 'test'))
    allow(OpenAI::Client).to receive(:new).and_return(client)
    allow(client).to receive(:chat) do |parameters:|
      parameters.dig(:response_format, :json_schema, :name) == 'diagnosis' ? ai(off_topic: false, title: 'Squeal', category: 'BRAKES', diagnosis: diagnosis) : ai(off_topic: false, content: 'When?')
    end
  end

  def start(attributes = car, message = 'Brakes squeal')
    post '/api/v1/guest_chat', params: { car: attributes, message: message }, as: :json
    json_body['token']
  end

  def answer(token, text = 'Yes')
    post '/api/v1/guest_chat/message', params: { message: text }, headers: { 'X-Guest-Token' => token }, as: :json
  end

  def finish(token = start)
    3.times { |i| answer(token, "Answer #{i + 1}") }
    token
  end

  def claim(token: nil, as_account: account)
    post '/api/v1/guest_chat/claim', headers: auth_headers(as_account).merge('X-Guest-Token' => token.to_s), as: :json
  end

  # The shared helper always logs in as `account`.
  def auth_headers(user)
    post '/api/v1/login', params: { email: user.email, password: 'password' }, as: :json
    { 'Authorization' => response.headers['Authorization'] }
  end

  it 'asks three questions without an account and stops before the diagnosis' do
    finish

    expect(json_body['complete']).to be(true)
    expect(json_body['messages'].map { |m| m['role'] }).to eq(%w[user assistant] * 3 + %w[user])
    expect(client).to have_received(:chat).exactly(3).times
  end

  it 'refuses more messages after the last answer' do
    answer(finish)

    expect(response).to have_http_status(:forbidden)
    expect(client).to have_received(:chat).exactly(3).times
  end

  it 'shows a chat only to the holder of its token' do
    token = start

    get '/api/v1/guest_chat', headers: { 'X-Guest-Token' => token }
    expect(json_body['messages'].size).to eq(2)
    get '/api/v1/guest_chat', headers: { 'X-Guest-Token' => 'wrong' }
    expect(response).to have_http_status(:not_found)
    get '/api/v1/guest_chat'
    expect(response).to have_http_status(:not_found)
  end

  it 'rejects an invalid car and saves nothing without calling the AI' do
    start(car.merge(year: 1700))

    expect(response).to have_http_status(422)
    expect(GuestChat.count).to eq(0)
    expect(client).not_to have_received(:chat)
  end

  it 'saves nothing when the message is off topic' do
    allow(client).to receive(:chat).and_return(ai(off_topic: true))
    start

    expect(response).to have_http_status(422)
    expect(GuestChat.count).to eq(0)
  end

  it 'drops null bytes, which Postgres cannot store' do
    start(car.merge(make: "Hon\u0000da"), "Brakes\u0000 squeal")

    expect(response).to have_http_status(:created)
    expect(GuestChat.first.car.make).to eq('Honda')
    expect(GuestChat.first.messages.first.content).to eq('Brakes squeal')
  end

  it 'expires after a week' do
    token = start
    GuestChat.update_all(created_at: 8.days.ago)

    get '/api/v1/guest_chat', headers: { 'X-Guest-Token' => token }
    expect(response).to have_http_status(:not_found)
    expect(GuestChat.expired.count).to eq(1)
  end

  it 'does not save an answer based on an outdated copy of the chat' do
    start
    first, second = GuestChat.first, GuestChat.first
    entry = { 'role' => 'user', 'content' => 'x' }

    expect(first.append(entry)).to be_truthy
    expect(second.append(entry)).to be(false)
    expect(GuestChat.first.transcript.size).to eq(3)
  end

  describe 'claiming' do
    it 'moves the conversation and car into the account and diagnoses it' do
      claim(token: finish)

      expect(response).to have_http_status(:created)
      chat = account.chats.find(json_body['chat_id'])
      expect(chat.messages.pluck(:content).first(7)).to eq([ 'Brakes squeal', 'When?', 'Answer 1', 'When?', 'Answer 2', 'When?', 'Answer 3' ])
      expect(chat.messages.last.diagnosis['summary']).to eq('Worn pads')
      expect(chat.title).to eq('Squeal')
      expect(account.cars.pluck(:make)).to eq([ 'Honda' ])
      expect(account.reload.onboarding_done).to be(true)
      expect(GuestChat.count).to eq(0)
    end

    it 'takes the country along, for local prices' do
      post '/api/v1/guest_chat', params: { car: car, message: 'Brakes squeal', country: 'DE' }, as: :json
      claim(token: finish(json_body['token']))

      expect(account.reload.country).to eq('DE')
      expect(account.chats.sole.diagnosis).to include('country' => 'DE', 'currency' => 'EUR')
    end

    it 'ignores an unknown country and keeps the one of the account' do
      account.update!(country: 'RS')
      post '/api/v1/guest_chat', params: { car: car, message: 'Brakes squeal', country: 'XX' }, as: :json
      claim(token: finish(json_body['token']))

      expect(account.reload.country).to eq('RS')
    end

    it 'is waiting after registration even without the token' do
      post '/api/v1/register', params: {
        email: 'new@example.com', password: 'password', 'password-confirm': 'password', guest_token: finish
      }, as: :json
      registered = Account.find_by!(email: 'new@example.com')
      registered.update!(status: :verified)

      get '/api/v1/current-user', headers: auth_headers(registered)
      expect(json_body['guest_chat_waiting']).to be(true)
      claim(as_account: registered)
      expect(response).to have_http_status(:created)
    end

    it 'cannot take a chat that belongs to another account' do
      token = finish
      GuestChat.update_all(account_id: create(:account).id)

      claim(token: token)
      expect(response).to have_http_status(:not_found)
    end

    it 'keeps the chat open at the last question when the diagnosis fails' do
      token = finish
      allow(client).to receive(:chat).and_raise(Faraday::TimeoutError)
      claim(token: token)

      expect(response).to have_http_status(:created)
      expect(account.chats.first.messages.last).to have_attributes(role: 'assistant', content: 'When?')
      expect(account.chats.first.user_message_count).to eq(3)
    end

    it 'moves the chat into an account that already has a different car' do
      saved = create(:car, account: account)
      claim(token: finish)

      expect(response).to have_http_status(:created)
      chat = account.chats.find(json_body['chat_id'])
      expect(chat.car).to have_attributes(make: 'Honda', model: 'Civic')
      expect(chat.messages.last.diagnosis['summary']).to eq('Worn pads')
      expect(account.cars).to contain_exactly(saved, chat.car)
    end

    it 'reuses the saved car when it was typed a little differently' do
      saved = create(:car, account: account, **car)
      claim(token: finish(start({ make: 'honda ', model: 'CIVIC', year: 2015 })))

      expect(account.chats.sole.car).to eq(saved)
      expect(account.cars.count).to eq(1)
    end

    it 'adds the car when the engine is a different one' do
      create(:car, account: account, **car, size: 2000)
      claim(token: finish)

      expect(account.cars.count).to eq(2)
    end

    describe 'when the free chats are used up' do
      before do
        saved = create(:car, account: account, **car)
        3.times { create(:chat, account: account, car: saved) }
      end

      def waiting?
        get '/api/v1/current-user', headers: auth_headers(account)
        json_body['guest_chat_waiting']
      end

      it 'refuses but keeps the answers for the account' do
        claim(token: finish)

        expect(response).to have_http_status(422)
        expect(json_body['error']).to include('keep your answers until')
        expect(account.chats.count).to eq(3)
        expect(GuestChat.sole).to have_attributes(account_id: account.id, complete?: true)
        expect(waiting?).to be(false)
      end

      it 'gives the diagnosis without the token once there is room' do
        claim(token: finish)
        account.reload.update!(monthly_chats_count: 0)

        expect(waiting?).to be(true)
        claim
        expect(response).to have_http_status(:created)
        expect(account.chats.find(json_body['chat_id']).diagnosis['summary']).to eq('Worn pads')
        expect(GuestChat.count).to eq(0)
      end

      it 'claims the chat of this browser before an older kept one' do
        claim(token: finish)
        account.reload.update!(monthly_chats_count: 0)
        claim(token: start(car, 'Engine rattles'))

        expect(account.chats.find(json_body['chat_id']).messages.first.content).to eq('Engine rattles')
        expect(GuestChat.sole.messages.first.content).to eq('Brakes squeal')
      end
    end

    it 'needs a login' do
      post '/api/v1/guest_chat/claim', headers: { 'X-Guest-Token' => finish }, as: :json
      expect(response).to have_http_status(:unauthorized)
    end
  end

  describe 'limits' do
    around do |example|
      store, enabled = Rack::Attack.cache.store, Rack::Attack.enabled
      Rack::Attack.cache.store = ActiveSupport::Cache::MemoryStore.new
      Rack::Attack.enabled = true
      example.run
    ensure
      Rack::Attack.cache.store = store
      Rack::Attack.enabled = enabled
    end

    it 'allows five new chats a day per visitor' do
      5.times { start }
      expect(response).to have_http_status(:created)
      start
      expect(response).to have_http_status(:too_many_requests)
    end

    it 'caps the AI calls of all visitors together, whatever their IP' do
      stub_const('Rack::Attack::INTERNAL_SECRET', 'shared-secret')
      stub_const('Rack::Attack::GUEST_AI_CALLS_PER_DAY', 3)

      statuses = (1..6).map do |i|
        post '/api/v1/guest_chat', params: { car: car, message: 'Brakes squeal' }, as: :json,
          headers: { 'X-Client-IP' => "203.0.113.#{i}", 'X-Internal-Secret' => 'shared-secret' }
        response.status
      end

      expect(statuses).to eq([ 201, 201, 201, 429, 429, 429 ])
      expect(client).to have_received(:chat).exactly(3).times
    end

    it 'cannot be avoided by writing the path differently' do
      5.times { start }

      [ '/api/v1/guest_chat.json', '/api/v1/guest_chat/', '/api/v1//guest_chat' ].each do |path|
        post path, params: { car: car, message: 'Brakes squeal' }, as: :json
        expect(response).to have_http_status(:too_many_requests), path
      end
      expect(client).to have_received(:chat).exactly(5).times
    end
  end
end
