# frozen_string_literal: true

module EcoflowDashboard
  # USD rate in UAH for the header, from a provider chosen in .env (EXCHANGE_RATE).
  module ExchangeRate
    Error = Class.new(EcoflowDashboard::Error)

    # Fetched every 15 min; a quote older than this is shown as unavailable
    STALE_AFTER = 3600

    # buy / sale: UAH per 1 USD, the bank's buying and selling rates. buy is the one shown and compared
    # (what a sold dollar brings); previous: buy rate on the last earlier day (nil when unknown);
    # at: when it was fetched
    Quote = Data.define(:buy, :sale, :previous, :at) do
      # :up — the dollar got more expensive since the previous day, :down — cheaper, :flat — same or unknown
      def trend
        return :flat if previous.nil? || buy == previous

        buy > previous ? :up : :down
      end

      def stale?(now) = now - at > STALE_AFTER
    end

    # PrivatBank cash rate in branches (free, no key). coursid=5: branches, 11: cards / Privat24
    class PrivatBank
      URL = URI('https://api.privatbank.ua/p24api/pubinfo?json&exchange&coursid=5')

      def fetch(now = Time.now) = parse(HttpJson.get(URL, error: Error), now)

      # [{"ccy":"USD","base_ccy":"UAH","buy":"44.95000","sale":"45.45455"}, ...]
      def parse(json, now)
        usd = json.find { |row| row.is_a?(Hash) && row['ccy'] == 'USD' } if json.is_a?(Array)
        buy, sale = usd&.values_at('buy', 'sale')&.map { |v| Float(v.to_s, exception: false) }
        raise Error, 'privatbank: no USD rate in the response' unless buy&.positive? && sale&.positive?

        Quote.new(buy: buy, sale: sale, previous: nil, at: now)
      end
    end

    PROVIDERS = { 'privatbank' => PrivatBank }.freeze

    # The last buy rate of each day in a small JSON file, so the change since yesterday
    # survives a restart: {"2026-11-27": 45.40, "2026-11-28": 45.45}
    class DailyLog
      KEEP_DAYS = 7

      def initialize(path)
        @path = path
      end

      # Saves the quote as today's rate; returns it with `previous` set to the last earlier day's rate
      def record(quote)
        today    = quote.at.to_date.iso8601
        days     = load
        previous = days.select { |day, _| day < today }.max_by(&:first)&.last
        unless days[today] == quote.buy # most polls repeat today's rate: spare the flash a rewrite
          days[today] = quote.buy
          save(days.sort.last(KEEP_DAYS).to_h)
        end
        quote.with(previous: previous)
      end

      private

      # A missing or damaged file only loses the comparison, never the rate itself
      def load
        days = JSON.parse(File.read(@path))
        days.is_a?(Hash) ? days.select { |_, rate| rate.is_a?(Numeric) } : {}
      rescue SystemCallError, JSON::ParserError
        {}
      end

      def save(days)
        FileUtils.mkdir_p(File.dirname(@path))
        File.write("#{@path}.tmp", JSON.generate(days))
        File.rename("#{@path}.tmp", @path)
      end
    end

    def self.source(provider)
      klass = PROVIDERS.fetch(provider) do
        raise Error, "Unknown EXCHANGE_RATE #{provider.inspect} (#{PROVIDERS.keys.join(', ')})"
      end
      klass.new
    end
  end
end
