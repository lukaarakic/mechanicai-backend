class Api::V1::ShopReportsController < ApplicationController
  skip_before_action :require_auth, only: :shared
  before_action :load_chat, except: %i[index shared offer_viewed]

  # Longer than the OpenAI timeout; only matters if the process dies meanwhile.
  WRITE_LOCK_TTL = 2.minutes

  # Reports the account bought or made, so a buyer without Pro finds them again.
  def index
    reports = ShopReport.opened.joins(:chat).where(chats: { account_id: current_account.id }).includes(chat: :car).order(created_at: :desc).limit(50)
    render json: reports.map { |r|
      { chat_id: r.chat_id, title: r.chat.title, car: r.chat.car.slice(:year, :make, :model), ready: r.content.present?, created_at: r.created_at }
    }
  end

  def show
    render_report
  end

  def create
    quote = params[:quote].to_s.delete("\u0000").strip
    return render_error("The quote is too long") if quote.length > ShopReport::QUOTE_MAX_LENGTH

    report = ShopReport.create_or_find_by!(chat: @chat)
    return render_error("Buy the Shop Report first.", :forbidden) unless report.accessible?

    lock = "shop-report/#{report.id}"
    unless Rails.cache.write(lock, true, unless_exist: true, expires_in: WRITE_LOCK_TTL)
      return render_error("Your report is already being written. Please wait a moment.", :conflict)
    end

    begin
      report.reload
      if !is_subscribed && report.generations_remaining.zero?
        return render_error("You've updated this report #{ShopReport::MAX_GENERATIONS} times, which is the limit.", :forbidden)
      end

      current_account.count_pro_message { ShopReportWriter.new(report).call(quote) }
    ensure
      Rails.cache.delete(lock)
    end
    render_report
  rescue Account::MonthlyLimitError => e
    render_error(e.message, :forbidden)
  rescue DiagnosticMessageService::OffTopicError => e
    render_error(e.message)
  rescue Faraday::Error, JSON::ParserError, AiRequest::InvalidResponseError
    render_error("We couldn't write your report just now. Please try again.", :internal_server_error)
  end

  def checkout
    current_account.record_first(:checkout_started_at)
    return render_error("The Shop Report isn't on sale yet.") unless ShopReport.for_sale?
    return render_error("You already have the Shop Report for this problem.") if @chat.shop_report&.accessible? || is_subscribed

    customer = current_account.paddle_customer!
    transaction_id = ShopReportPurchase.new(@chat).start(customer.processor_id)
    render json: { transaction_id: transaction_id, customer_id: customer.processor_id }
  rescue StandardError => e
    Rails.logger.error("Shop report checkout failed for chat=#{@chat.id}: #{e.class} #{e.message}")
    render_error("Unable to start checkout. Please try again.", :internal_server_error)
  end

  def confirm
    render json: { paid: ShopReportPurchase.new(@chat).confirm }
  rescue StandardError => e
    Rails.logger.error("Shop report confirm failed for chat=#{@chat.id}: #{e.class} #{e.message}")
    render json: { paid: false }
  end

  def share
    report = @chat.shop_report
    return render_error("Make the report first.") unless report&.content

    render json: { share_token: report.share! }
  end

  def unshare
    @chat.shop_report&.update!(share_token: nil)
    head :no_content
  end

  # Anyone with the link. Leaves out the account, the chat and the quote as typed.
  def shared
    token = params[:token].to_s
    report = ShopReport.where.not(content: nil).find_by(share_token: token) if token.present?
    return render_error("Report not found", :not_found) unless report

    render json: { diagnosis: report.chat.diagnosis, content: report.content, written_at: report.updated_at }
  end

  # The first time the account saw a price after a diagnosis (see SignupFunnel).
  def offer_viewed
    current_account.record_first(:offer_viewed_at)
    head :no_content
  end

  private

  def load_chat
    @chat = current_account.chats.find(params[:chat_id])
    render_error("Finish the diagnosis first.") unless @chat.diagnosis
  rescue ActiveRecord::RecordNotFound
    render_error("Chat not found", :not_found)
  end

  def render_report
    report = @chat.reload.shop_report
    render json: {
      title: @chat.title,
      diagnosis: @chat.diagnosis,
      access: is_subscribed || report&.purchase_active? || false,
      for_sale: ShopReport.for_sale?,
      expires_at: report&.expires_at,
      content: report&.content,
      quote: report&.quote,
      written_at: report&.content && report.updated_at,
      generations_remaining: is_subscribed ? nil : report&.generations_remaining,
      share_token: report&.share_token
    }
  end

  def render_error(message, status = :unprocessable_entity)
    render json: { error: message }, status: status
  end
end
