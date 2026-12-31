# The structured content of a ShopReport, rendered by the frontend
# (mechanicai-frontend app/components/report/ShopReportView). Works like
# DiagnosisReport: SCHEMA is sent to OpenAI, and .sanitize keeps only known
# values and bounded strings, because model output is untrusted.
module ShopReportContent
  VERDICTS = %w[fair high low unclear].freeze
  FITS = %w[yes unsure no].freeze
  # Left out of the lines, so the total isn't counted twice.
  TOTAL_LINE = /\A(sub|grand)?[\s-]*total( (due|price|amount))?\z/i

  MAX_ITEMS = 12
  MAX_QUESTIONS = 7
  MAX_LINES = 6

  include DiagnosisReport::Fields
  extend DiagnosisReport::Fields

  def self.lines(description) = { type: "array", items: { type: "string" }, description: description }

  SCHEMA = object(
    tell_the_shop: string("2-4 sentences the owner can read out to describe the problem: car, symptoms, when it happens."),
    quote_check: object(
      verdict: enum(VERDICTS, "The whole quote against typical prices. unclear when there is no quote or it can't be judged."),
      summary: string("1-3 sentences with the overall view of the quote. Empty when there is no quote."),
      items: {
        type: "array",
        description: "Every line of the quote, in order, without totals and subtotals. Empty when there is no quote.",
        items: object(
          item: string("The part or job, in plain words."),
          quoted: string("The amount exactly as quoted, with its currency, or 'not priced'."),
          amount: { type: "integer", description: "The quoted amount in whole US dollars, negative for a discount, 0 if not priced." },
          low: { type: "integer", description: "Low end of a typical price in US dollars, 0 if unknown." },
          high: { type: "integer", description: "High end of a typical price in US dollars, 0 if unknown." },
          fits_problem: enum(FITS, "Whether this job makes sense for the diagnosed problem."),
          note: string("1-2 sentences on why, and what to ask about this line.")
        )
      },
      stated_total: { type: "integer", description: "The total written in the quote, in whole US dollars, 0 if the quote gives none. Never add it up yourself." },
      missing: lines("Things the quote leaves out that the owner should have in writing, max 6.")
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
  def self.sanitize(raw, quote:)
    return nil unless raw.is_a?(Hash)

    questions = hashes(raw["questions"], MAX_QUESTIONS).filter_map do |q|
      question = text(q["question"], LONG_TEXT)
      { "question" => question, "good_answer" => text(q["good_answer"], LONG_TEXT) } if question
    end
    tell_the_shop = text(raw["tell_the_shop"], LONG_TEXT * 2)
    return nil if questions.empty? || tell_the_shop.nil?

    quote_check = quote ? sanitize_quote_check(raw["quote_check"], quote) : nil
    return nil if quote && quote_check.nil?

    {
      "tell_the_shop" => tell_the_shop,
      "quote_check" => quote_check,
      "questions" => questions,
      "warning_signs" => texts(raw["warning_signs"]),
      "before_paying" => texts(raw["before_paying"])
    }
  end

  def self.sanitize_quote_check(raw, quote)
    return nil unless raw.is_a?(Hash)

    summary = text(raw["summary"], LONG_TEXT)
    return nil if summary.nil?

    lines = Array.wrap(raw["items"]).grep(Hash).reject { |i| TOTAL_LINE.match?(i["item"].to_s.strip) }
    items = lines.first(MAX_ITEMS).filter_map do |i|
      item = text(i["item"], SHORT_TEXT) or next
      low, high = [ price(i["low"]), price(i["high"]) ].sort
      {
        "item" => item,
        "quoted" => text(i["quoted"], SHORT_TEXT),
        "typical" => high.zero? ? nil : { "low" => low, "high" => high },
        "verdict" => verdict(amount(i["amount"]), low, high),
        "fits_problem" => pick(i["fits_problem"], FITS, "unsure"),
        "note" => text(i["note"], LONG_TEXT)
      }
    end

    { "verdict" => pick(raw["verdict"], VERDICTS, "unclear"), "summary" => summary, "items" => items,
      "total" => total(raw["stated_total"], lines, quote), "missing" => texts(raw["missing"]) }
  end

  # Worked out here, so the label always agrees with the range next to it.
  def self.verdict(amount, low, high)
    return "unclear" if high.zero? || !amount.positive?
    return "low" if amount < low

    amount > high ? "high" : "fair"
  end

  # What the quote adds up to in dollars, or nil without prices. The total the
  # model read is used only if that number is really in the quote.
  def self.total(stated, lines, quote)
    stated = price(stated)
    written = quote.delete(",").scan(/\d+(?:\.\d+)?/).any? { |n| n.to_f.round == stated }
    total = stated.positive? && written ? stated : lines.sum { |i| amount(i["amount"]) }
    total if total.positive?
  end

  def self.amount(value) = Integer(value, exception: false).to_i.clamp(-MAX_PRICE, MAX_PRICE)

  def self.hashes(value, max) = Array.wrap(value).grep(Hash).first(max)
  def self.texts(value) = Array.wrap(value).first(MAX_LINES).filter_map { |line| text(line, LONG_TEXT) }

  private_class_method :lines, :sanitize_quote_check, :verdict, :total, :amount, :hashes, :texts
end
