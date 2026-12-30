require 'rails_helper'

RSpec.describe Marketing::Llm do
  let(:client) { instance_double(OpenAI::Client) }
  let(:text) { "Don't ignore it. That's about two hundred fifty dollars!" }

  def spoken(transcript, data: 'mp3 bytes')
    { 'choices' => [ { 'message' => { 'audio' => { 'data' => Base64.encode64(data), 'transcript' => transcript } } } ] }
  end

  def speech = described_class.speech(text, voice: 'ash', instructions: 'Quick pace.')

  before do
    stub_const('ENV', ENV.to_h.merge('OPENAI_API_KEY' => 'test').except('OPENAI_TTS_MODEL'))
    allow(OpenAI::Client).to receive(:new).and_return(client)
  end

  it 'returns the MP3 of the text read aloud' do
    allow(client).to receive(:chat).and_return(spoken('Don’t ignore it, that’s about two hundred fifty dollars.'))

    expect(speech).to eq('mp3 bytes')
    expect(client).to have_received(:chat).once.with(
      parameters: hash_including(model: 'gpt-audio-1.5', modalities: %w[text audio], audio: { voice: 'ash', format: 'mp3' })
    )
  end

  it 'tries again when the voice changes the wording' do
    allow(client).to receive(:chat).and_return(spoken('Sure! Here it is.', data: 'wrong'), spoken(text, data: 'right'))

    expect(speech).to eq('right')
  end

  it 'warns when the wording never matches' do
    allow(client).to receive(:chat).and_return(spoken('Sure! Here it is.'))

    expect { speech }.to output(/listen before posting/).to_stderr
    expect(client).to have_received(:chat).exactly(3).times
  end

  it 'fails when there is no audio' do
    allow(client).to receive(:chat).and_return('choices' => [ { 'message' => { 'content' => 'Hi' } } ])

    expect { speech }.to raise_error(described_class::Error, /no audio/)
  end
end
