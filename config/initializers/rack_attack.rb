require "jwt"

# The Next.js server calls this API on behalf of every user, so request.ip is
# the frontend server's IP for all traffic. The frontend forwards the real
# client IP in X-Client-IP together with a shared secret; we only trust that
# header when the secret matches. Authenticated limits are keyed by account.
class Rack::Attack
  Rack::Attack.cache.store = Rails.cache

  INTERNAL_SECRET = ENV["INTERNAL_API_SECRET"].presence

  # Whether the request comes from our own frontend server.
  def self.from_frontend?(request)
    secret = request.get_header("HTTP_X_INTERNAL_SECRET").to_s
    INTERNAL_SECRET.present? && ActiveSupport::SecurityUtils.secure_compare(secret, INTERNAL_SECRET)
  end

  def self.client_ip(request)
    forwarded = request.get_header("HTTP_X_CLIENT_IP").to_s.split(",").first.to_s.strip

    if forwarded.present? && from_frontend?(request)
      forwarded
    else
      request.ip
    end
  end

  # Account id from a valid JWT, falling back to the client IP.
  def self.account_or_ip(request)
    token = request.get_header("HTTP_AUTHORIZATION").to_s.sub(/\ABearer:?\s+/, "").strip
    if token.present? && (secret = ENV["JWT_SECRET"].presence)
      payload = JWT.decode(token, secret, true, algorithm: "HS256").first
      return "account:#{payload["account_id"]}" if payload["account_id"]
    end
    "ip:#{client_ip(request)}"
  rescue JWT::DecodeError
    "ip:#{client_ip(request)}"
  end

  def self.login_param(request)
    # Same check as the Rodauth JSON parser, so no accepted body skips the limit.
    return unless request.content_type.to_s.match?(%r{\Aapplication/json\b}i)

    body = request.body.read
    request.body.rewind
    params = JSON.parse(body)
    return unless params.is_a?(Hash)

    params["email"].to_s.scrub("").downcase.strip.presence
  rescue JSON::ParserError
    nil
  end

  AUTH_PATHS = %r{\A/api/v1/(login|register|reset-password-request|reset-password|verify-account|verify-account-resend)\z}
  SENSITIVE_ACCOUNT_PATHS = %r{\A/api/v1/(change-password|close-account)\z}
  GUEST_START_PATH = %r{\A/api/v1/guest_chat(\.[^/]*)?\z}
  GUEST_AI_PATHS = %r{\A/api/v1/guest_chat(/message)?(\.[^/]*)?\z}
  GUEST_CLAIM_PATH = %r{\A/api/v1/guest_chat/claim(\.[^/]*)?\z}
  # AI calls a day for all visitors without an account together, so abuse can't
  # run up the OpenAI bill. 0 turns the questions before signup off.
  GUEST_AI_CALLS_PER_DAY = Integer(ENV.fetch("GUEST_AI_CALLS_PER_DAY", 500))
  # Rails also routes these with a format suffix (/api/v1/chats.json).
  AI_PATHS = %r{\A/api/v1/chats(/[^/]+/(messages|shop_report))?(\.[^/]*)?\z}

  # The largest real request is a 4000-character message, so refuse big bodies
  # before anything parses them and uses up the server's memory.
  MAX_BODY_BYTES = 1.megabyte

  # Only our frontend may call the API. It runs the bot check on signup, which a
  # script calling the API itself would skip. Paddle's webhook and /up are
  # outside /api. Without INTERNAL_API_SECRET (local development) nothing is refused.
  blocklist(NOT_FRONTEND = "not from the frontend") do |request|
    INTERNAL_SECRET && request.path.start_with?("/api/") && !from_frontend?(request)
  end

  blocklist("oversized body") { |request| request.content_length.to_i > MAX_BODY_BYTES }

  throttle("api/client", limit: 300, period: 5.minutes) do |request|
    account_or_ip(request) if request.path.start_with?("/api/v1")
  end

  throttle("auth/ip", limit: 20, period: 1.minute) do |request|
    client_ip(request) if request.post? && request.path.match?(AUTH_PATHS)
  end

  # Slow down credential stuffing and email flooding against one address.
  throttle("auth/email", limit: 5, period: 5.minutes) do |request|
    login_param(request) if request.post? && request.path.match?(AUTH_PATHS)
  end

  throttle("account/sensitive", limit: 5, period: 5.minutes) do |request|
    account_or_ip(request) if request.post? && request.path.match?(SENSITIVE_ACCOUNT_PATHS)
  end

  throttle("ai/client", limit: 10, period: 1.minute) do |request|
    account_or_ip(request) if request.post? && request.path.match?(AI_PATHS)
  end

  throttle("ai/guest-claim", limit: 5, period: 1.minute) do |request|
    account_or_ip(request) if request.post? && request.path.match?(GUEST_CLAIM_PATH)
  end

  # Visitors without an account. A full set of questions takes 4 requests. The
  # total comes last, so requests already refused per visitor don't use it up.
  throttle("guest/start", limit: 5, period: 1.day) do |request|
    client_ip(request) if request.post? && request.path.match?(GUEST_START_PATH)
  end

  throttle("guest/client", limit: 30, period: 1.day) do |request|
    client_ip(request) if request.post? && request.path.match?(GUEST_AI_PATHS)
  end

  throttle("guest/total", limit: ->(_request) { GUEST_AI_CALLS_PER_DAY }, period: 1.day) do |request|
    "all" if request.post? && request.path.match?(GUEST_AI_PATHS)
  end

  self.blocklisted_responder = lambda do |request|
    status, error =
      if request.env["rack.attack.matched"] == NOT_FRONTEND
        [ 403, "Please use the DashClue website." ]
      else
        [ 413, "That request is too large." ]
      end
    [ status, { "Content-Type" => "application/json" }, [ { error: error }.to_json ] ]
  end

  self.throttled_responder = lambda do |_request|
    [
      429,
      { "Content-Type" => "application/json" },
      [ { error: "Too many requests. Please wait a moment and try again." }.to_json ]
    ]
  end
end

Rack::Attack.enabled = !Rails.env.test?
