require 'rails_helper'

RSpec.describe Rack::Attack do
  def request_with(headers)
    Rack::Request.new(Rack::MockRequest.env_for('/api/v1/login', { 'REMOTE_ADDR' => '10.0.0.1' }.merge(headers)))
  end

  before { stub_const('Rack::Attack::INTERNAL_SECRET', 'shared-secret') }

  it 'trusts X-Client-IP when the internal secret matches' do
    request = request_with('HTTP_X_CLIENT_IP' => '203.0.113.7', 'HTTP_X_INTERNAL_SECRET' => 'shared-secret')
    expect(described_class.client_ip(request)).to eq('203.0.113.7')
  end

  it 'ignores X-Client-IP without the internal secret' do
    request = request_with('HTTP_X_CLIENT_IP' => '203.0.113.7', 'HTTP_X_INTERNAL_SECRET' => 'wrong')
    expect(described_class.client_ip(request)).to eq('10.0.0.1')
  end

  it 'tells the frontend whether its secret matches', type: :request do
    get '/api/v1/caller', headers: { 'X-Internal-Secret' => 'shared-secret' }
    expect(response.parsed_body).to eq('trusted' => true)
    get '/api/v1/caller', headers: { 'X-Internal-Secret' => 'wrong' }
    expect(response.parsed_body).to eq('trusted' => false)
  end

  it 'keys authenticated requests by account' do
    token = JWT.encode({ 'account_id' => 'abc' }, ENV.fetch('JWT_SECRET'), 'HS256')
    request = request_with('HTTP_AUTHORIZATION' => token)
    expect(described_class.account_or_ip(request)).to eq('account:abc')
  end

  it 'falls back to the client IP for forged tokens' do
    token = JWT.encode({ 'account_id' => 'abc' }, 'not-the-secret', 'HS256')
    request = request_with('HTTP_AUTHORIZATION' => token)
    expect(described_class.account_or_ip(request)).to eq('ip:10.0.0.1')
  end

  describe 'throttled requests' do
    around do |example|
      store = described_class.cache.store
      described_class.enabled = true
      described_class.cache.store = ActiveSupport::Cache::MemoryStore.new
      freeze_time { example.run }
    ensure
      described_class.enabled = false
      described_class.cache.store = store
    end

    def statuses(times)
      Array.new(times) { yield; response.status }
    end

    it 'limits AI requests that add a format to the path', type: :request do
      expect(statuses(11) { post '/api/v1/chats.json' }.last).to eq(429)
    end

    it 'limits guesses per email for every JSON content type Rodauth accepts', type: :request do
      body = { email: 'a@example.com', password: 'wrong-password' }.to_json
      result = statuses(6) do
        post '/api/v1/login', params: body, headers: { 'CONTENT_TYPE' => 'application/json-x' }
      end
      expect(result.first).to eq(401)
      expect(result.last).to eq(429)
    end
  end

  it 'filters emailed tokens from the logs' do
    filter = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters)
    expect(filter.filter('key' => 'abc_secret')).to eq('key' => '[FILTERED]')
  end
end
