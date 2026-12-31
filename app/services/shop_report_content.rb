# The structured content of a ShopReport, rendered by the frontend
# (mechanicai-frontend app/components/report/ShopReportView). Works like
# DiagnosisReport: SCHEMA is sent to OpenAI, and .sanitize keeps only known
# values and bounded strings, because model output is untrusted.
module ShopReportContent
  VERDICTS = %w[fair high low unclear].freeze
  FITS = %w[yes unsure no].freeze
  COVERS = %w[parts_and_labor parts labor other].freeze
  # Left out of the lines, so the total isn't counted twice.
  TOTAL_LINE = /\A(sub|grand)?[\s-]*total( (due|price|amount))?\z/i

  MAX_ITEMS = 12
  MAX_QUESTIONS = 7
  MAX_LINES = 6

  include DiagnosisReport::Fields
  extend DiagnosisReport::Fields

  def self.lines(description) = { type: "array", items: { type: "string" }, description: description }

  SCHEMA = object(
    tell_the_shop: string("2-4 sentences the owner can read out to describe the problem: car, symptoms, when it happens, and what they aren't sure about. Only what the owner said."),
    quote_check: object(
      items: {
        type: "array",
        description: "Every line of the quote, in order, without totals and subtotals. Empty when there is no quote.",
        items: object(
          item: string("The part or job, in plain words."),
          quoted: string("The amount exactly as quoted, with its currency, or 'not priced'."),
          amount: { type: "integer", description: "The quoted amount in whole units of the currency you were told to use, negative for a discount, 0 if not priced." },
          covers: enum(COVERS, "What the amount pays for. parts when the quote bills the labor for this job on another line. other for fees and supplies."),
          low: { type: "integer", description: "Low end of a typical price, in the currency you were told to use, for exactly what this line covers, without labor when it covers parts, 0 if unknown." },
          high: { type: "integer", description: "High end of that typical price in the same currency, 0 if unknown." },
          fits_problem: enum(FITS, "Whether this job makes sense for the diagnosed problem."),
          note: string("1-2 sentences on why, and what to ask about this line. Agrees with how the amount compares to low and high.")
        )
      },
      stated_total: { type: "integer", description: "The total written in the quote, in whole units of the currency you were told to use, 0 if the quote gives none. Never add it up yourself." },
      missing: lines("Things the quote leaves out that the owner should have in writing, max 6."),
      # Last, because the model writes the fields in this order and should judge the lines first.
      verdict: enum(VERDICTS, "The whole quote against typical prices. unclear when there is no quote or it can't be judged."),
      summary: string("1-3 sentences: the one thing to do or question first, and which lines explain a gap to the diagnosis's estimate. No total, because the app shows it. Empty when there is no quote.")
    ),
    questions: {
      type: "array",
      description: "4-7 questions to ask the shop before saying yes, most important first.",
      items: object(
        question: string("The question, in words the owner can say."),
        good_answer: string("What a good answer sounds like, and what answer should worry them.")
      )
    },
    warning_signs: lines("3-6 signs in this repair that mean get a second opinion."),
    before_paying: lines("3-6 things to check or ask for when collecting the car.")
  )

  # Returns the cleaned content, or nil when the model's output is unusable.
  def self.sanitize(raw, quote:, currency: "USD")
    return nil unless raw.is_a?(Hash)

    questions = hashes(raw["questions"], MAX_QUESTIONS).filter_map do |q|
      question = text(q["question"], LONG_TEXT)
      { "question" => question, "good_answer" => text(q["good_answer"], LONG_TEXT) } if question
    end
    tell_the_shop = text(raw["tell_the_shop"], LONG_TEXT * 2)
    return nil if questions.empty? || tell_the_shop.nil?

    quote_check = quote ? sanitize_quote_check(raw["quote_check"], quote, currency) : nil
    return nil if quote && quote_check.nil?

    {
      "tell_the_shop" => tell_the_shop,
      "quote_check" => quote_check,
      "questions" => questions,
      "warning_signs" => texts(raw["warning_signs"]),
      "before_paying" => texts(raw["before_paying"])
    }
  end

  def self.sanitize_quote_check(raw, quote, currency)
    return nil unless raw.is_a?(Hash)

    summary = text(raw["summary"], LONG_TEXT)
    return nil if summary.nil?

    lines = Array.wrap(raw["items"]).grep(Hash).reject { |i| TOTAL_LINE.match?(i["item"].to_s.strip) }
    items = lines.first(MAX_ITEMS).filter_map do |i|
      item = text(i["item"], SHORT_TEXT) or next
      low, high = [ price(i["low"], currency), price(i["high"], currency) ].sort
      {
        "item" => item,
        "quoted" => text(i["quoted"], SHORT_TEXT),
        "typical" => high.zero? ? nil : { "low" => low, "high" => high },
        "verdict" => verdict(amount(i["amount"], currency), low, high),
        "covers" => pick(i["covers"], COVERS, "other"),
        "fits_problem" => pick(i["fits_problem"], FITS, "unsure"),
        "note" => text(i["note"], LONG_TEXT)
      }
    end

    { "verdict" => pick(raw["verdict"], VERDICTS, "unclear"), "summary" => summary, "items" => items,
      "total" => total(raw["stated_total"], lines, quote, currency), "missing" => texts(raw["missing"]) }
  end

  # Worked out here, so the label always agrees with the range next to it.
  def self.verdict(amount, low, high)
    return "unclear" if high.zero? || !amount.positive?
    return "low" if amount < low

    amount > high ? "high" : "fair"
  end

  # What the quote adds up to, or nil without prices. The total the
  # model read is used only if that number is really in the quote.
  def self.total(stated, lines, quote, currency)
    stated = price(stated, currency)
    written = quote.delete(",").scan(/\d+(?:\.\d+)?/).any? { |n| n.to_f.round == stated }
    total = stated.positive? && written ? stated : lines.sum { |i| amount(i["amount"], currency) }
    total if total.positive?
  end

  def self.hashes(value, max) = Array.wrap(value).grep(Hash).first(max)
  def self.texts(value) = Array.wrap(value).first(MAX_LINES).filter_map { |line| text(line, LONG_TEXT) }

  private_class_method :lines, :sanitize_quote_check, :verdict, :total, :hashes, :texts
end
