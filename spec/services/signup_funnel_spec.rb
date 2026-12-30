require 'rails_helper'

RSpec.describe SignupFunnel do
  def diagnose(account)
    chat = create(:chat, account: account)
    create(:message, chat: chat, role: 'assistant', diagnosis: { 'summary' => 'Worn pads' })
  end

  def pay(account)
    customer = account.set_payment_processor(:paddle_billing, processor_id: "ctm_#{account.id}")
    Pay::Subscription.create!(customer: customer, processor_id: "sub_#{account.id}", processor_plan: "pri_1", name: "default", status: "canceled")
  end

  before do
    create(:account, status: :unverified, signup_path: '/')
    create(:account, signup_path: '/codes/p0420')
    create(:chat, account: create(:account, signup_path: '/codes/p0420')) # started but no diagnosis yet

    payer = create(:account, signup_path: '/codes/p0420', offer_viewed_at: Time.current, checkout_started_at: Time.current, report_bought_at: Time.current)
    2.times { diagnose(payer) }
    pay(payer)

    create(:account, status: :closed, signup_path: '/')
    create(:account, created_at: 60.days.ago)
    create(:account).update_columns(created_at: nil)
  end

  it 'counts accounts per stage and page, busiest page first' do
    funnel = described_class.new(since: 30.days.ago)

    expect(funnel.totals).to eq(signed_up: 4, verified: 3, diagnosed: 1, offer_viewed: 1, upgrade_clicked: 1, bought_report: 1, bought_yearly: 1)
    expect(funnel.by_path.to_a).to eq([
      [ '/codes/p0420', { signed_up: 3, verified: 3, diagnosed: 1, offer_viewed: 1, upgrade_clicked: 1, bought_report: 1, bought_yearly: 1 } ],
      [ '/', { signed_up: 1, verified: 0, diagnosed: 0, offer_viewed: 0, upgrade_clicked: 0, bought_report: 0, bought_yearly: 0 } ]
    ])
  end

  it 'includes accounts with an unknown signup date or page for all time' do
    funnel = described_class.new

    expect(funnel.totals[:signed_up]).to eq(6)
    expect(funnel.by_path['(unknown)'][:signed_up]).to eq(2)
  end

  it 'counts only the yearly price once it is set' do
    stub_const('ENV', ENV.to_h.merge('PADDLE_YEARLY_PRICE_ID' => 'pri_1'))
    expect(described_class.new.totals[:bought_yearly]).to eq(1)

    stub_const('ENV', ENV.to_h.merge('PADDLE_YEARLY_PRICE_ID' => 'pri_yearly'))
    expect(described_class.new.totals[:bought_yearly]).to eq(0)
  end
end
