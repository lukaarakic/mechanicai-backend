# The diagnostic questions for visitors without an account. Rack::Attack limits
# how often these endpoints can call the AI, per visitor and in total.
class Api::V1::GuestChatsController < ApplicationController
  skip_before_action :require_auth, except: :claim

  MAX_CONTENT_LENGTH = 4000

  rescue_from DiagnosticMessageService::OffTopicError do |e|
    render json: { error: e.message }, status: :unprocessable_entity
  end

  def show
    render_guest(find_guest || return)
  end

  def create
    attributes = params.expect(car: [ :make, :model, :year, :size, :power ])
    car = Car.new(attributes.to_h.transform_values { |value| without_null_bytes(value) })
    car.validate
    car.errors.delete(:account)
    if car.errors.any?
      return render json: { error: car.errors.full_messages.to_sentence }, status: :unprocessable_entity
    end

    content = message_content or return
    guest = GuestChat.start(car, country: params[:country])
    guest.transcript = [ user_entry(content), assistant_entry(guest, content) ]
    guest.save!
    render_guest(guest, status: :created, token: guest.token)
  rescue Faraday::Error, JSON::ParserError, DiagnosticMessageService::InvalidResponseError
    render_ai_error
  end

  # The last answer is only saved. Its reply is the diagnosis, which the
  # visitor gets after signing up.
  def message
    guest = find_guest or return
    if guest.complete?
      return render json: { error: "Create a free account to see your diagnosis." }, status: :forbidden
    end

    content = message_content or return
    entries = [ user_entry(content) ]
    entries << assistant_entry(guest, content) if guest.user_message_count + 1 < GuestChat::USER_MESSAGES

    if guest.append(*entries)
      render_guest(guest)
    else
      render json: { error: "Your last answer is already saved. Please refresh the page." }, status: :conflict
    end
  rescue Faraday::Error, JSON::ParserError, DiagnosticMessageService::InvalidResponseError
    render_ai_error
  end

  def claim
    chat = GuestChatClaim.new(current_account, guest_token).call
    render json: { chat_id: chat.id }, status: :created
  rescue GuestChatClaim::NotFoundError
    render json: { error: "Chat not found" }, status: :not_found
  rescue GuestChatClaim::RefusedError => e
    render json: { error: e.message }, status: :unprocessable_entity
  end

  private

  def guest_token = request.headers["X-Guest-Token"]

  def find_guest
    guest = GuestChat.find_by_token(guest_token)
    render json: { error: "Chat not found" }, status: :not_found unless guest
    guest
  end

  def message_content
    content = without_null_bytes(params.expect(:message).to_s).strip
    return content if content.present? && content.length <= MAX_CONTENT_LENGTH

    error = content.blank? ? "Message content is required" : "Message content is too long"
    render json: { error: error }, status: :unprocessable_entity
    nil
  end

  # Postgres can't store null bytes, so drop them before paying for a reply.
  def without_null_bytes(value) = value.is_a?(String) ? value.delete("\u0000") : value

  def user_entry(content) = { "role" => "user", "content" => content }

  def assistant_entry(guest, content)
    { "role" => "assistant", "content" => DiagnosticMessageService.new(guest, false).ask(content).content }
  end

  def render_guest(guest, status: :ok, **extra)
    messages = guest.messages.each_with_index.map { |m, i| { id: "#{guest.id}-#{i}", role: m.role, content: m.content } }
    render json: { messages: messages, complete: guest.complete?, **extra }, status: status
  end

  def render_ai_error
    render json: { error: "Unable to process message. Please try again." }, status: :internal_server_error
  end
end
