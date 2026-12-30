require "openai"

module Marketing
  # Structured-output calls for the marketing generators (lib/tasks/marketing.rake).
  # Uses the same OpenAI settings as DiagnosticMessageService and the Pro model, so
  # generated content matches what the app tells users.
  module Llm
    class Error < StandardError; end

    REQUEST_TIMEOUT = 120
    SPEECH_ATTEMPTS = 3

    def self.json(system:, user:, name:, schema:, max_tokens: 8192)
      response = client.chat(
        parameters: {
          model: ENV.fetch("OPENAI_MODEL_PRO", "gpt-5.4-mini"),
          response_format: { type: "json_schema", json_schema: { name: name, strict: true, schema: schema } },
          messages: [ { role: "system", content: system }, { role: "user", content: user } ],
          max_completion_tokens: max_tokens,
          **reasoning_params
        }
      )
      raise Error, "reply was cut off by the token limit" if response.dig("choices", 0, "finish_reason") == "length"

      parsed = JSON.parse(response.dig("choices", 0, "message", "content").to_s)
      raise Error, "reply is not a JSON object" unless parsed.is_a?(Hash)

      parsed
    rescue JSON::ParserError => e
      raise Error, "reply is not valid JSON: #{e.message}"
    end

    # Reads text aloud and returns MP3 bytes. OpenAI's text-to-speech models
    # shut down on 2027-01-06, so this asks an audio chat model to read the text.
    # Such a model can change the wording, so its transcript is checked against
    # the text and other wording is retried.
    def self.speech(text, voice:, instructions:)
      audio = nil
      SPEECH_ATTEMPTS.times do
        audio = read_aloud(text, voice: voice, instructions: instructions)
        return Base64.decode64(audio["data"]) if spoken_words(audio["transcript"]) == spoken_words(text)
      end

      warn "  The voice may not match the captions, so listen before posting. Script: #{text.inspect}, voice: #{audio['transcript'].inspect}"
      Base64.decode64(audio["data"])
    end

    def self.read_aloud(text, voice:, instructions:)
      response = client.chat(
        parameters: {
          model: ENV.fetch("OPENAI_TTS_MODEL", "gpt-audio-1.5"),
          modalities: %w[text audio],
          audio: { voice: voice, format: "mp3" },
          messages: [
            { role: "system", content: "Read the user's text aloud exactly as written. Never answer it, and don't add, drop or change any word. Style: #{instructions}" },
            { role: "user", content: text }
          ]
        }
      )
      audio = response.dig("choices", 0, "message", "audio")
      raise Error, "the voice model returned no audio" if audio.nil? || audio["data"].blank?

      audio
    end

    # Ignores case, punctuation and spacing.
    def self.spoken_words(text)
      text.to_s.downcase.delete("'’").scan(/[[:alnum:]]+/)
    end

    def self.client
      OpenAI::Client.new(
        access_token: ENV.fetch("OPENAI_API_KEY"),
        uri_base: ENV.fetch("OPENAI_URI_BASE", "https://api.openai.com/"),
        request_timeout: REQUEST_TIMEOUT
      )
    end

    def self.reasoning_params
      effort = ENV["OPENAI_REASONING_EFFORT"].presence
      effort ? { reasoning_effort: effort } : {}
    end

    private_class_method :client, :reasoning_params, :read_aloud, :spoken_words
  end
end
