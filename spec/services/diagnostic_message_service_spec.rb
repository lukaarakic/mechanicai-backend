require 'rails_helper'

RSpec.describe DiagnosticMessageService do
  let(:chat) { create(:chat) }
  let(:client) { instance_double(OpenAI::Client) }

  def reply(hash)
    { 'choices' => [ { 'message' => { 'content' => hash.to_json } } ] }
  end

  before do
    stub_const('ENV', ENV.to_h.merge('OPENAI_API_KEY' => 'test'))
    allow(OpenAI::Client).to receive(:new).and_return(client)
  end

  it 'saves the user message and the reply together' do
    allow(client).to receive(:chat).and_return(reply(title: nil, category: nil, content: 'Does it squeal when cold?'))

    described_class.new(chat, false).call('Brakes squeal')

    expect(chat.messages.pluck(:role, :content)).to eq([ %w[user Brakes\ squeal], [ 'assistant', 'Does it squeal when cold?' ] ])
  end

  it 'leaves unknown engine size and power out of the prompt' do
    chat.car.update!(size: nil, power: nil)
    allow(client).to receive(:chat).and_return(reply(title: nil, category: nil, content: 'When?'))

    described_class.new(chat, false).call('Loses range')

    expect(client).to have_received(:chat) do |args|
      prompt = args[:parameters][:messages].first[:content]
      expect(prompt).to include("The user is driving a #{chat.car.year} #{chat.car.make} #{chat.car.model}.")
    end
  end

  it 'saves nothing when OpenAI fails' do
    allow(client).to receive(:chat).and_raise(Faraday::TimeoutError)

    expect { described_class.new(chat, false).call('Brakes squeal') }.to raise_error(Faraday::TimeoutError)
    expect(chat.messages).to be_empty
  end

  describe 'model choice' do
    before { allow(client).to receive(:chat).and_return(reply(title: nil, category: nil, content: 'When did it start?')) }

    def sent_parameters
      parameters = nil
      expect(client).to have_received(:chat) { |args| parameters = args[:parameters] }
      parameters
    end

    it 'uses the cheap model with low reasoning for free users' do
      stub_const('ENV', ENV.to_h.except('OPENAI_MODEL_FREE', 'OPENAI_REASONING_EFFORT'))
      described_class.new(chat, false).call('Brakes squeal')

      expect(sent_parameters).to include(model: 'gpt-6-luna', reasoning_effort: 'low')
      expect(sent_parameters.dig(:response_format, :type)).to eq('json_schema')
    end

    it "keeps the Pro model and its own reasoning default for subscribers" do
      stub_const('ENV', ENV.to_h.except('OPENAI_MODEL_PRO', 'OPENAI_REASONING_EFFORT'))
      described_class.new(chat, true).call('Brakes squeal')

      expect(sent_parameters).to include(model: 'gpt-5.4-mini')
      expect(sent_parameters).not_to have_key(:reasoning_effort)
    end

    it 'lets the environment override the model and the reasoning effort' do
      stub_const('ENV', ENV.to_h.merge('OPENAI_MODEL_FREE' => 'other-model', 'OPENAI_REASONING_EFFORT' => 'medium'))
      described_class.new(chat, false).call('Brakes squeal')

      expect(sent_parameters).to include(model: 'other-model', reasoning_effort: 'medium')
    end
  end

  it 'saves nothing when the reply is empty' do
    allow(client).to receive(:chat).and_return(reply(title: nil, category: nil, content: ''))

    expect { described_class.new(chat, false).call('Brakes squeal') }.to raise_error(described_class::InvalidResponseError)
    expect(chat.messages).to be_empty
  end

  it 'saves nothing when the reply was cut off by the token limit' do
    truncated = reply(title: nil, category: nil, content: 'Most likely')
    truncated['choices'][0]['finish_reason'] = 'length'
    allow(client).to receive(:chat).and_return(truncated)

    expect { described_class.new(chat, false).call('Brakes squeal') }.to raise_error(described_class::InvalidResponseError)
    expect(chat.messages).to be_empty
  end

  it 'saves nothing and raises when the message is off topic' do
    allow(client).to receive(:chat).and_return(reply(off_topic: true, title: nil, category: nil, content: 'def fizzbuzz; end'))

    expect { described_class.new(chat, false).call('Write me a Python script') }.to raise_error(described_class::OffTopicError)
    expect(chat.messages).to be_empty
  end

  it 'tells the model to stay on cars' do
    allow(client).to receive(:chat).and_return(reply(off_topic: false, title: nil, category: nil, content: 'When did it start?'))

    described_class.new(chat, false).call('Brakes squeal')

    expect(client).to have_received(:chat).with(
      parameters: hash_including(messages: array_including(hash_including(role: 'system', content: a_string_including('Set off_topic to true'))))
    )
  end

  it 'keeps the questions unambiguous and rechecks unclear answers on all three question turns' do
    allow(client).to receive(:chat).and_return(reply(off_topic: false, title: nil, category: nil, content: 'When?'))

    3.times { described_class.new(chat, false).call('yes') }

    expect(client).to have_received(:chat).with(
      parameters: hash_including(messages: array_including(hash_including(role: 'system', content: a_string_including(described_class::QUESTION_RULE))))
    ).exactly(3).times
  end

  describe 'the diagnosing turn' do
    let(:diagnosis) do
      {
        summary: 'Squealing from the front wheels when braking',
        severity: 'Moderate',
        drive_safety: 'safe',
        safety_note: 'Pads will wear into the rotors if ignored.',
        causes: [
          { name: 'Worn brake pads', likelihood: 'High', detail: 'Squeal is worst when cold.', check: 'Look at the pad thickness.' },
          { name: 'Glazed rotors', likelihood: 'Low', detail: 'Hard braking can glaze them.', check: 'Look for a shiny rotor.' }
        ],
        diy: { verdict: 'yes', difficulty: 'Moderate', summary: 'You need a jack and a socket set.', steps: [ 'Lift the car', 'Swap the pads' ] },
        costs: [ { repair: 'Front brake pads', low: 150, high: 300, note: 'parts and labour' } ],
        cost_note: 'Prices vary by region.'
      }
    end

    before { create_list(:message, 3, chat: chat, role: 'user') }

    it 'asks for a structured diagnosis with a strict schema' do
      allow(client).to receive(:chat).and_return(reply(title: 'Pads', category: 'BRAKES', diagnosis: diagnosis))

      described_class.new(chat, false).call('Only when cold')

      expect(client).to have_received(:chat) do |parameters:|
        expect(parameters[:response_format]).to include(type: 'json_schema')
        expect(parameters[:response_format][:json_schema]).to include(strict: true)
        expect(parameters[:messages].first[:content]).to include('safe to drive', 'US dollars', 'kilometers', described_class::UNCLEAR_ANSWERS_RULE)
      end
    end

    it 'saves the diagnosis and a Markdown version of it' do
      allow(client).to receive(:chat).and_return(reply(title: 'Pads', category: 'BRAKES', diagnosis: diagnosis))

      described_class.new(chat, false).call('Only when cold')

      saved = chat.messages.where(role: 'assistant').last
      car = chat.car
      expect(saved.diagnosis).to include('summary' => diagnosis[:summary], 'severity' => 'Moderate', 'vehicle' => "#{car.year} #{car.make} #{car.model}")
      expect(saved.diagnosis['causes'].first).to include('name' => 'Worn brake pads', 'likelihood' => 'High')
      expect(saved.content).to include('## Most Likely Causes', '**Worn brake pads** (High)', '## Estimated Repair Cost', '$150–$300')
      expect(chat.reload.category).to eq('BRAKES')
    end

    it 'gives local prices when a country is set, and keeps them after it changes' do
      chat.account.update!(country: 'RS')
      costs = [ { repair: 'Front brake pads', low: 9_000, high: 180_000, note: '' } ]
      allow(client).to receive(:chat).and_return(reply(title: 'Pads', category: 'BRAKES', diagnosis: diagnosis.merge(costs: costs)))

      described_class.new(chat, false).call('Only when cold')

      expect(client).to have_received(:chat) do |parameters:|
        expect(parameters[:messages].first[:content]).to include('The user is in Serbia. Give all prices in RSD')
        expect(parameters.to_json).not_to match(/US dollar/)
      end
      saved = chat.messages.where(role: 'assistant').last
      expect(saved.diagnosis).to include('country' => 'RS', 'currency' => 'RSD')
      expect(saved.content).to include('9,000 RSD–180,000 RSD')

      chat.account.update!(country: 'DE')
      expect(chat.price_region.currency).to eq('RSD')
    end

    it 'saves nothing when the diagnosis is unusable' do
      allow(client).to receive(:chat).and_return(reply(title: 'Pads', category: 'BRAKES', diagnosis: diagnosis.merge(causes: [])))

      expect { described_class.new(chat, false).call('Only when cold') }.to raise_error(described_class::InvalidResponseError)
      expect(chat.messages.where(role: 'assistant')).to be_empty
    end
  end

  it 'uses miles when the user prefers them' do
    chat.account.update!(distance_unit: 'mi')
    allow(client).to receive(:chat).and_return(reply(title: nil, category: nil, content: 'ok'))

    described_class.new(chat, false).call('Brakes squeal')

    expect(client).to have_received(:chat) do |parameters:|
      expect(parameters[:messages].first[:content]).to include('distances in miles')
    end
  end

  it 'replaces unknown categories and truncates long titles from the model' do
    allow(client).to receive(:chat).and_return(reply(title: 'x' * 300, category: 'HACKED', content: '## Most Likely Causes'))

    described_class.new(chat, true).call('Brakes squeal')

    expect(chat.reload.category).to eq('UNKNOWN')
    expect(chat.title.length).to eq(Chat::TITLE_MAX_LENGTH)
  end
end
