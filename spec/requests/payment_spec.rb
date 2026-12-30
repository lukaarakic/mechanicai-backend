require 'rails_helper'

RSpec.describe 'Payment', type: :request do
  let!(:account) { create(:account) }

  it 'records the first upgrade click, even when Paddle fails' do
    allow_any_instance_of(Pay::PaddleBilling::Customer).to receive(:api_record).and_raise(StandardError, 'down')
    headers = auth_headers(account)

    post "/api/v1/accounts/#{account.id}/payment/subscribe", headers: headers, as: :json
    expect(response).to have_http_status(:internal_server_error)
    first_click = account.reload.checkout_started_at
    expect(first_click).to be_present

    post "/api/v1/accounts/#{account.id}/payment/subscribe", headers: headers, as: :json
    expect(account.reload.checkout_started_at).to eq(first_click)
  end
end
