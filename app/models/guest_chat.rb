# The diagnostic questions answered by a visitor who has no account yet. The
# visitor holds a random token; only its digest is stored. Signing up turns the
# guest chat into a normal chat (see GuestChatClaim), and the diagnosis itself
# is only generated then.
class GuestChat < ApplicationRecord
  LIFETIME = 7.days
  # The problem plus the answers to the three diagnostic questions.
  USER_MESSAGES = DiagnosticMessageService::DIAGNOSIS_TURN + 1

  Entry = Data.define(:role, :content)

  belongs_to :account, optional: true

  scope :active, -> { where(created_at: LIFETIME.ago..) }
  scope :expired, -> { where(created_at: ...LIFETIME.ago) }

  attr_reader :token

  def self.digest(token) = Digest::SHA256.hexdigest(token)

  def self.find_by_token(token)
    active.find_by(token_digest: digest(token)) if token.present?
  end

  def self.start(car, country: nil)
    new(country: PriceRegion.new(country).code, car: car.attributes.slice("make", "model", "year", "size", "power")).tap(&:generate_token)
  end

  def generate_token
    @token = SecureRandom.urlsafe_base64(32)
    self.token_digest = self.class.digest(@token)
  end

  # The part of the Chat interface that DiagnosticMessageService reads.
  def car = Car.new(super)
  def messages = transcript.map { |entry| Entry.new(role: entry["role"], content: entry["content"]) }
  def user_message_count = messages.count { |message| message.role == "user" }
  def distance_unit = "km"
  def price_region = PriceRegion.new(country)

  def complete? = user_message_count >= USER_MESSAGES

  # False if another request added to the chat since this copy was loaded.
  def append(*entries)
    seen = transcript.size
    with_lock do
      next false unless transcript.size == seen

      update!(transcript: transcript + entries)
    end
  end
end
