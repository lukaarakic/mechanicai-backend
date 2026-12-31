# Where repair prices are for: the country a user picked, or US prices when they
# didn't. Picking one is optional.
#
# config/countries.json has a copy in mechanicai-frontend (app/content). It lists
# US dollars for countries whose own currency loses value so fast that prices the
# AI has learned are out of date, e.g. Argentina and Turkey.
class PriceRegion
  COUNTRIES = JSON.parse(Rails.root.join("config/countries.json").read).index_by { |c| c["code"] }.freeze
  SYMBOLS = { "USD" => "$", "EUR" => "€", "GBP" => "£" }.freeze

  # "€1,200", or "1,200 RSD" for a currency without a symbol everyone knows.
  def self.money(amount, currency)
    number = ActiveSupport::NumberHelper.number_to_delimited(amount)
    symbol = SYMBOLS[currency || "USD"]
    symbol ? "#{symbol}#{number}" : "#{number} #{currency}"
  end

  # The country's code, or nil when it isn't one we know.
  attr_reader :code

  def initialize(code)
    @code = code if COUNTRIES.key?(code)
  end

  def name = COUNTRIES.dig(code, "name")
  def currency = COUNTRIES.dig(code, "currency") || "USD"

  # Told to the model wherever it may write a price.
  def prompt_rule
    unit = currency == "USD" ? "US dollars ($)" : currency
    return "Give all prices in #{unit}." unless code

    "The user is in #{name}. Give all prices in #{unit}, as an independent shop in #{name} would typically charge " \
      "with local labour rates and parts prices. Do not convert US prices."
  end
end
