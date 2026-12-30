require 'rails_helper'

# Attacks that worked in the security test of 2026-12-30.
RSpec.describe 'Attacks', type: :request do
  include ActiveJob::TestHelper

  let(:json) { { 'CONTENT_TYPE' => 'application/json' } }

  def login(email, password) = post('/api/v1/login', params: { email: email, password: password }, as: :json)

  describe 'two signups with the same email' do
    let(:email) { 'owner@example.com' }

    def register(password)
      post '/api/v1/register', params: { email: email, password: password, 'password-confirm': password }, as: :json
    end

    def verify(**params)
      mail = ActionMailer::Base.deliveries.reverse.find { |m| m.to == [ email ] }
      key = mail.text_part.decoded[/key=([\w-]+)/, 1]
      post '/api/v1/verify-account', params: { key: key, **params }, as: :json
    end

    around { |example| perform_enqueued_jobs { example.run } }

    it 'lets only the owner of the address choose the password, whoever signed up first' do
      %w[first-password second-password].each { |password| register(password) }

      verify
      expect(response).to have_http_status(422)
      expect(json_body['field-error'].first).to eq('password')
      expect(Account.find_by!(email: email)).to be_unverified

      verify(password: 'chosen-password', 'password-confirm': 'typo-password')
      expect(json_body['field-error'].first).to eq('password-confirm')
      verify(password: 'short', 'password-confirm': 'short')
      expect(response).to have_http_status(422)

      verify(password: 'chosen-password', 'password-confirm': 'chosen-password')
      expect(response).to have_http_status(:ok)
      expect(response.headers['Authorization']).to be_present

      %w[first-password second-password].each do |password|
        login(email, password)
        expect(response).to have_http_status(:unauthorized)
      end
      login(email, 'chosen-password')
      expect(response).to have_http_status(:ok)
    end

    it 'verifies without a question when both signups used the same password' do
      2.times { register('owner-password') }
      verify
      expect(response).to have_http_status(:ok)
    end

    it 'leaves a verified account alone' do
      register('owner-password')
      verify
      register('stranger-password')

      login(email, 'owner-password')
      expect(response).to have_http_status(:ok)
      expect(Account.find_by!(email: email).password_contested).to be(false)
    end
  end

  it 'ignores login details in the query string, which would skip the limit per email' do
    account = create(:account)
    post "/api/v1/login?email=#{account.email}", params: { password: 'password' }.to_json, headers: json

    expect(response).to have_http_status(:unauthorized)
  end

  it 'refuses oversized bodies' do
    Rack::Attack.enabled = true
    post '/api/v1/login', params: "{\"a\":\"#{'x' * 1.megabyte}\"}", headers: json

    expect(response).to have_http_status(413)
  ensure
    Rack::Attack.enabled = false
  end

  describe 'input the database cannot store' do
    let(:account) { create(:account) }

    it 'drops null bytes from names and cars' do
      headers = auth_headers(account)
      patch '/api/v1/update-user', params: { first_name: "Lu\u0000ka" }, headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(account.reload.first_name).to eq('Luka')

      post '/api/v1/cars', params: { car: { make: "V\u0000W", model: 'Golf', year: 2015 } }, headers: headers, as: :json
      expect(json_body['make']).to eq('VW')
    end

    it 'answers 404 for a shared report link with a null byte' do
      get '/api/v1/shared_reports/%00abc'
      expect(response).to have_http_status(:not_found)
    end

    it 'refuses a login that is not valid text' do
      Rack::Attack.enabled = true
      post '/api/v1/login', params: "{\"email\":\"\xFF\",\"password\":\"x\"}", headers: json
      expect(response).to have_http_status(:bad_request)
    ensure
      Rack::Attack.enabled = false
    end
  end
end
