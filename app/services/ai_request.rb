require "openai"

# One OpenAI call that must answer with a JSON object.
module AiRequest
  class InvalidResponseError < StandardError; end

  REQUEST_TIMEOUT = 60

  def self.json(paid:, messages:, response_format:)
    response = client.chat(
      parameters: {
        model: model(paid),
        response_format: response_format,
        messages: messages,
        max_completion_tokens: paid ? 8192 : 4096,
        **reasoning_params(paid)
      }
    )

    if response.dig("choices", 0, "finish_reason") == "length"
      raise InvalidResponseError, "OpenAI reply was cut off by the token limit"
    end

    parsed = JSON.parse(response.dig("choices", 0, "message", "content").to_s)
    raise InvalidResponseError, "OpenAI reply is not a JSON object" unless parsed.is_a?(Hash)

    parsed
  end

  def self.client
    OpenAI::Client.new(
      access_token: ENV.fetch("OPENAI_API_KEY"),
      uri_base: ENV.fetch("OPENAI_URI_BASE", "https://api.openai.com/"),
      request_timeout: REQUEST_TIMEOUT
    )
  end

  def self.model(paid)
    paid ? ENV.fetch("OPENAI_MODEL_PRO", "gpt-5.4-mini") : ENV.fetch("OPENAI_MODEL_FREE", "gpt-6-luna")
  end

  # Reasoning models spend part of max_completion_tokens on hidden reasoning,
  # which is billed as output and can leave too little for the answer. The free
  # model defaults to "medium", so free chats ask for "low" to stay cheap.
  # OPENAI_REASONING_EFFORT overrides this for every chat.
  def self.reasoning_params(paid)
    effort = ENV["OPENAI_REASONING_EFFORT"].presence || (paid ? nil : "low")
    effort ? { reasoning_effort: effort } : {}
  end

  private_class_method :client, :model, :reasoning_params
end
