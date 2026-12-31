# Moves a guest chat into an account as a normal chat, together with its car,
# then asks for the diagnosis the visitor signed up to see.
class GuestChatClaim
  class NotFoundError < StandardError; end

  # The account has used its free chats this month. The guest chat is kept, tied
  # to the account, and can be claimed once there is room (see ready_for?).
  class RefusedError < StandardError; end

  # The chat this browser just finished comes before an older one kept for the account.
  def self.waiting_for(account, token = nil)
    guest = GuestChat.find_by_token(token)
    return guest if guest && [ nil, account.id ].include?(guest.account_id)

    GuestChat.active.where(account: account).order(:created_at).last
  end

  def self.room_for?(account) = account.subscribed? || account.free_chats_remaining.positive?

  # Whether claiming without a token would work now.
  def self.ready_for?(account) = waiting_for(account).present? && room_for?(account)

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
    kept = nil
    result = @account.with_lock do
      guest = self.class.waiting_for(@account, @token) or raise NotFoundError
      unless self.class.room_for?(@account)
        guest.update!(account: @account)
        kept = guest
        next
      end

      guest.destroy!
      # Saved even if the free plan's one car is a different one: refusing would
      # throw away the answers, and the monthly chats already limit free use.
      car = find_or_build_car(guest)
      car.save!
      @account.update!(onboarding_done: true, country: guest.country || @account.country)
      messages = guest.messages
      last_answer = messages.pop.content if guest.complete?
      chat = @account.chats.create!(car: car)
      # One timestamp per message keeps them in order.
      start = Time.current - messages.size.seconds
      messages.each_with_index { |m, i| chat.messages.create!(role: m.role, content: m.content, created_at: start + i.seconds) }
      [ chat, last_answer ]
    end
    raise RefusedError, refusal_message(kept) if kept

    result
  end

  # The saved car if it is the same one, even when it was typed a little
  # differently or without the engine details.
  def find_or_build_car(guest)
    typed = guest.car
    @account.cars.order(:created_at).detect { |car| same_car?(car, typed) } ||
      @account.cars.new(typed.attributes.slice("make", "model", "year", "size", "power"))
  end

  def same_car?(car, typed)
    car.year == typed.year &&
      %i[make model].all? { |name| car[name].to_s.squish.casecmp?(typed[name].to_s.squish) } &&
      %i[size power].all? { |name| car[name].nil? || typed[name].nil? || car[name] == typed[name] }
  end

  def refusal_message(guest)
    "You've used your #{Account::FREE_CHATS_PER_MONTH} free diagnostics this month. " \
      "We'll keep your answers until #{(guest.created_at + GuestChat::LIFETIME).strftime("%B %-d")}. Get Pro to see this diagnosis now."
  end

  # If this fails the chat stays open at the last question, so the user can
  # answer it again.
  def answer(chat, content)
    @account.count_pro_message { DiagnosticMessageService.new(chat, @account.subscribed?).call(content) }
  rescue StandardError => e
    Rails.logger.error("Diagnosis after signup failed for chat=#{chat.id}: #{e.class} #{e.message}")
  end
end
