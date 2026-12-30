# Moves a guest chat into an account as a normal chat, together with its car,
# then asks for the diagnosis the visitor signed up to see.
class GuestChatClaim
  class NotFoundError < StandardError; end

  # The account has no room for the chat on its plan. The guest chat is gone.
  class RefusedError < StandardError; end

  def self.waiting_for(account, token = nil)
    guest = GuestChat.active.where(account: account).order(:created_at).last
    return guest if guest

    guest = GuestChat.find_by_token(token)
    guest if guest && guest.account_id.nil?
  end

  def initialize(account, token)
    @account = account
    @token = token
  end

  def call
    chat, last_answer = move
    answer(chat, last_answer) if last_answer
    chat
  end

  private

  # The account lock makes parallel claims take turns; the second finds nothing.
  def move
    refusal = nil
    result = @account.with_lock do
      guest = self.class.waiting_for(@account, @token) or raise NotFoundError
      guest.destroy!
      car = find_or_build_car(guest)
      refusal = refusal_for(car)
      next if refusal

      car.save!
      @account.update!(onboarding_done: true)
      messages = guest.messages
      last_answer = messages.pop.content if guest.complete?
      chat = @account.chats.create!(car: car)
      # One timestamp per message keeps them in order.
      start = Time.current - messages.size.seconds
      messages.each_with_index { |m, i| chat.messages.create!(role: m.role, content: m.content, created_at: start + i.seconds) }
      [ chat, last_answer ]
    end
    raise refusal if refusal

    result
  end

  def find_or_build_car(guest)
    attributes = guest.car.attributes.slice("make", "model", "year", "size", "power")
    @account.cars.find_by(attributes) || @account.cars.new(attributes)
  end

  def refusal_for(car)
    return if @account.subscribed?

    message =
      if @account.free_chats_remaining.zero?
        "You've reached your free limit of #{Account::FREE_CHATS_PER_MONTH} chats per month."
      elsif car.new_record? && @account.cars.where.not(id: nil).exists?
        "The free plan includes one car, and you already have a different one saved."
      end
    RefusedError.new(message) if message
  end

  # If this fails the chat stays open at the last question, so the user can
  # answer it again.
  def answer(chat, content)
    @account.count_pro_message { DiagnosticMessageService.new(chat, @account.subscribed?).call(content) }
  rescue StandardError => e
    Rails.logger.error("Diagnosis after signup failed for chat=#{chat.id}: #{e.class} #{e.message}")
  end
end
