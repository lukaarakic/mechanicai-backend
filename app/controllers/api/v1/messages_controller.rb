class Api::V1::MessagesController < ApplicationController
  MAX_CONTENT_LENGTH = 4000
  # Longer than the OpenAI timeout; only matters if the process dies mid-reply.
  REPLY_LOCK_TTL = 2.minutes

  def create
    chat = current_account.chats.find(params[:chat_id])

    content = message_content
    if content.blank?
      render json: { error: "Message content is required" }, status: :unprocessable_entity
      return
    end

    if content.length > MAX_CONTENT_LENGTH
      render json: { error: "Message content is too long" }, status: :unprocessable_entity
      return
    end

    # One reply at a time, so parallel requests can't all pass the free limit
    # before any of them is saved.
    unless Rails.cache.write(reply_lock_key(chat), true, unless_exist: true, expires_in: REPLY_LOCK_TTL)
      render json: { error: "Still answering your last message. Please wait a moment." }, status: :conflict
      return
    end

    begin
      if !is_subscribed && chat.messages_remaining.zero?
        render json: { error: limit_message(chat) }, status: :forbidden
        return
      end

      ai_message = current_account.count_pro_message { DiagnosticMessageService.new(chat, chat.paid?).call(content) }
    ensure
      Rails.cache.delete(reply_lock_key(chat))
    end

    render json: ai_message, status: :created

  rescue ActiveRecord::RecordNotFound
    render json: { error: "Chat not found" }, status: :not_found
  rescue Account::MonthlyLimitError => e
    render json: { error: e.message }, status: :forbidden
  rescue DiagnosticMessageService::OffTopicError => e
    render json: { error: e.message }, status: :unprocessable_entity
  rescue StandardError => e
    Rails.logger.error("Message creation failed for account=#{rodauth.account_id}: #{e.class} #{e.message}")
    render json: { error: "We couldn't get an answer just now. Your message wasn't counted, so please try again." }, status: :internal_server_error
  end

  private

  def limit_message(chat)
    if chat.plan == "report"
      "You've used the #{ShopReport::FOLLOW_UPS} follow-up questions that come with your Shop Report."
    else
      "Free chats are limited to #{Chat::FREE_USER_MESSAGES_PER_CHAT} messages. Get a Shop Report or Pro to keep asking."
    end
  end

  def reply_lock_key(chat)
    "chat-reply/#{chat.id}"
  end

  # Postgres can't store null bytes, so drop them before paying for a reply.
  def message_content
    content = params.key?(:content) ? params.expect(:content) : params.expect(message: [ :content ])[:content]
    content.to_s.delete("\u0000").strip
  rescue ActionController::ParameterMissing
    nil
  end
end
