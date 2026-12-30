require 'rails_helper'

# Attacks that worked in the security test of 2026-12-30.
RSpec.describe 'Attacks', type: :request do
  let(:json) { { 'CONTENT_TYPE' => 'application/json' } }

  def login(email, password) = post('/api/v1/login', params: { email: email, password: password }, as: :json)

  describe "signing up with someone else's email before they do" do
    def register(password, confirm: password)
      post '/api/v1/register', params: { email: 'owner@example.com', password: password, 'password-confirm': confirm }, as: :json
    end

    def verify
      Account.find_by!(email: 'owner@example.com').verified!
    end

    it "doesn't leave the stranger's password on the account" do
      register('stranger-password')
      register('owner-password')
      expect(response).to have_http_status(:forbidden)
      verify

      login('owner@example.com', 'stranger-password')
      expect(response).to have_http_status(:unauthorized)
      login('owner@example.com', 'owner-password')
      expect(response).to have_http_status(:ok)
    end

    it 'never changes the password of a verified account' do
      register('owner-password')
      verify
      register('stranger-password')

      login('owner@example.com', 'owner-password')
      expect(response).to have_http_status(:ok)
    end

    it 'keeps the password when the new one is invalid' do
      register('owner-password')
      register('short')
      register('other-password', confirm: 'different')
      verify

      login('owner@example.com', 'owner-password')
      expect(response).to have_http_status(:ok)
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
