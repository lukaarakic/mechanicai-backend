require 'rails_helper'

RSpec.describe 'Auth' do
  describe 'POST /api/v1/login', type: :request do
    let!(:account) { create(:account) }

    context 'with valid credentials' do
      it 'returns a JWT token' do
        post '/api/v1/login', params: { email: account.email, password: 'password' }, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.headers['Authorization']).to be_present
      end
    end

    context 'when already logged in' do
      it 'returns 400' do
        post '/api/v1/login', params: { email: account.email, password: 'password' }, as: :json
        token = response.headers['Authorization']

        post '/api/v1/login', params: { email: account.email, password: 'password' }, as: :json,
          headers: { 'Authorization' => token }

        expect(response).to have_http_status(:bad_request)
      end
    end

    context 'with invalid credentials' do
      it 'returns unauthorized' do
        post '/api/v1/login', params: { email: account.email, password: 'wrong' }, as: :json

        expect(response).to have_http_status(:unauthorized)
      end
    end
  end

  describe 'POST /api/v1/register', type: :request do
    context 'with valid params' do
      it 'creates a user' do
        post '/api/v1/register', params: {
          email: 'new@example.com',
          password: 'password',
          'password-confirm': 'password'
        }, as: :json

        expect(response).to have_http_status(200)
      end
    end

    context 'with the page the signup came from' do
      def register(signup_path)
        post '/api/v1/register', params: {
          email: 'new@example.com', password: 'password', 'password-confirm': 'password', signup_path: signup_path
        }, as: :json
        expect(response).to have_http_status(200)
        Account.find_by!(email: 'new@example.com')
      end

      it 'saves the page and the signup time' do
        account = register('/codes/p0420')

        expect(account.signup_path).to eq('/codes/p0420')
        expect(account.created_at).to be_within(1.minute).of(Time.current)
      end

      it 'ignores a value that is not a page path but still signs up' do
        expect(register('https://evil.example/?x=1').signup_path).to be_nil
      end
    end

    context 'with mismatched passwords' do
      it 'returns an error' do
        post '/api/v1/register', params: {
          email: 'new@example.com',
          password: 'password',
          'password-confirm': 'wrong'
        }, as: :json

        expect(response).to have_http_status(422)
      end
    end
  end
end
