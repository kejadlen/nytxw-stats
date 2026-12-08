require "date"
require "erb"
require "json"

require_relative "puzzle"

# A year-in-review page. Facts are computed here and set into
# wrapped.html.erb; the charts draw in the browser from #chart_data.
class Wrapped
  WEEK = [1, 2, 3, 4, 5, 6, 0].freeze
  # Anything faster is a timer glitch, like the 9-second 2014-03-10 save.
  MIN_SECONDS = 60
  TEMPLATE = File.join(__dir__, "wrapped.html.erb")

  # Times are compared in the local zone, so set TZ to change whose evening
  # "same day" and the hour-of-day chart mean.
  Solve = Data.define(:date, :seconds, :finished_at) do
    def same_day? = !finished_at.nil? && finished_at.to_date <= date
  end

  def self.load(dir = File.join(__dir__, "data"))
    Dir["#{dir}/*/*.json"].to_h {|path|
      y, m, d = path.match(%r{(\d{4})/(\d\d)-(\d\d)\.json\z}).captures.map(&:to_i)
      [Date.new(y, m, d), Puzzle.load(path)]
    }
  end

  def self.solve?(puzzle) = puzzle.complete? && puzzle.solve_seconds.to_i >= MIN_SECONDS

  # Years with at least one solve, the ones that can have a page.
  def self.years(puzzles) = puzzles.select { solve?(_2) }.keys.map(&:year).uniq.sort

  attr_reader :year, :first, :last, :solves, :page_years

  def initialize(puzzles, year)
    @year = year
    @puzzles = puzzles
    @all = puzzles.filter_map {|date, p|
      next unless self.class.solve?(p)
      Solve.new(date:, seconds: p.solve_seconds, finished_at: p.finished_at&.localtime)
    }.sort_by(&:date)
    @by_date = @all.to_h { [_1.date, _1] }
    @solves = @all.select { _1.date.year == year }
    raise ArgumentError, "There are no solved puzzles in #{year}." if @solves.empty?

    @page_years = self.class.years(puzzles)
    @prior = @all.select { _1.date.year == year - 1 }
    @first = Date.new(year, 1, 1)
    @last = [Date.new(year, 12, 31), puzzles.keys.select { _1.year == year }.max].min
  end

  def render = ERB.new(File.read(TEMPLATE), trim_mode: "-").result(binding)

  def days
    (first..last).map {|d|
      solve = @by_date[d]
      status =
        if solve then solve.same_day? ? :day : :late
        elsif (p = @puzzles[d]) && !p.complete? && p.solve_seconds.to_i.positive? then :open
        else :none
        end
      [d, status]
    }
  end

  def late = @solves.reject(&:same_day?)
  def unfinished = days.select { _2 == :open }.map(&:first)
  def unsaved = days.count { _2 == :none }

  # The newest save is unfinished, so it's probably being solved right now.
  def in_progress? = last == @puzzles.keys.max && days.last[1] == :open

  def total_seconds = @solves.sum(&:seconds)
  def mean_seconds = total_seconds.fdiv(@solves.size)
  def prior_mean_seconds = @prior.empty? ? nil : @prior.sum(&:seconds).fdiv(@prior.size)

  # Runs of consecutive same-day solves across all years, so a streak that
  # started last year counts at full length.
  def streaks
    @streaks ||= @all.select(&:same_day?).map(&:date)
      .slice_when { _2 != _1 + 1 }
      .map { _1.first.._1.last }
      .sort_by { -span(_1) }
  end

  def year_streaks = streaks.select { _1.end >= first && _1.begin <= last }
  def longest = year_streaks.first
  def previous_best(streak) = streaks.find { _1.end < streak.begin }
  def span(range) = (range.end - range.begin).to_i + 1

  def streak_ending(streak)
    if streak.end > last then "It carried on into #{streak.end.year}."
    elsif streak.end == last then "Still going."
    else "A #{Date::DAYNAMES[(streak.end + 1).wday]} ended it."
    end
  end

  def since = @all.first.date.year
  def timer_hours = (total_seconds / 60.0).round.divmod(60).first
  def timer_minutes = (total_seconds / 60.0).round.divmod(60).last

  def mean_comparison
    return "" unless prior_mean_seconds

    diff = (mean_seconds - prior_mean_seconds).round
    return ", level with #{year - 1}" if diff.zero?

    by = diff.abs < 60 ? plural(diff.abs, "second") : clock(diff.abs)
    ", #{by} #{diff.positive? ? "slower" : "faster"} than #{year - 1}"
  end

  def streak_range(streak)
    fmt = streak.begin.year == streak.end.year ? "%b %-d" : "%b %-d, %Y"
    "#{streak.begin.strftime(fmt)} – #{streak.end.strftime(fmt)}"
  end

  def weekdays
    @weekdays ||= WEEK.map {|w|
      now = @solves.select { _1.date.wday == w }.map(&:seconds)
      before = @prior.select { _1.date.wday == w }.map(&:seconds)
      {
        name: Date::DAYNAMES[w],
        median: median(now),
        prior: median(before),
        times: @solves.select { _1.date.wday == w }.map { [_1.date.iso8601, _1.seconds] },
      }
    }
  end

  def weekday_verdict
    deltas = weekdays.select { _1[:median] && _1[:prior] }.map { [_1[:name], _1[:median] - _1[:prior]] }
    return "#{year - 1} has no solves to compare against." if deltas.empty?

    faster = deltas.select { _2 < -10 }.map(&:first)
    slower = deltas.select { _2 > 10 }.map(&:first)
    parts = []
    parts << "#{sentence(faster)} got faster." if faster.any?
    parts << "#{sentence(slower)} got slower." if slower.any?
    parts.empty? ? "Every day held within ten seconds of #{year - 1}." : parts.join(" ")
  end

  def median_for(date) = weekdays.find { _1[:name] == Date::DAYNAMES[date.wday] }.fetch(:median)

  # Each solve against its weekday's median, so Mondays and Saturdays compare.
  def relative = @solves.map { [_1, _1.seconds.fdiv(median_for(_1.date))] }
  def best_relative = relative.min_by(&:last)
  def worst_relative = relative.max_by(&:last)

  def fastest(wday = nil) = on(wday).min_by(&:seconds)
  def slowest(wday = nil) = on(wday).max_by(&:seconds)

  def hours
    counts = Array.new(24, 0)
    @solves.each { counts[_1.finished_at.hour] += 1 if _1.finished_at }
    counts
  end

  def peak_hour = hours.each_with_index.max_by(&:first).last

  # The busiest four hours, wrapping past midnight: [start hour, count].
  def peak_window
    (0..23).map {|s| [s, (s...s + 4).sum { hours[_1 % 24] }] }.max_by(&:last)
  end

  def months
    (1..12).map {|m|
      { label: Date::MONTHNAMES[m][0], name: Date::MONTHNAMES[m],
        seconds: @solves.select { _1.date.month == m }.sum(&:seconds),
        partial: Date.new(year, m, -1) > last }
    }
  end

  def heaviest_month = months.max_by { _1[:seconds] }

  def years
    @years ||= @all.select { _1.date.year <= year }.group_by { _1.date.year }.sort.map {|y, solves|
      sats = solves.select { _1.date.saturday? }.map(&:seconds)
      { y:, n: solves.size, sat: median(sats) }
    }.select { _1[:sat] }
  end

  def lifetime = @all.count { _1.date.year <= year }

  def saturday_trend
    return "" if years.size < 2 || years.last[:y] != year

    slow = years.max_by { _1[:sat] }
    return "" if slow[:y] == year

    " The Saturday median went from #{clock(slow[:sat])} in #{slow[:y]} to #{clock(years.last[:sat])}."
  end

  def saturday_notes
    notes = []
    if years.size >= 2
      fast = years.min_by { _1[:sat] }
      notes << (fast[:y] == year ? "#{year} is the fastest Saturday year yet." :
                                   "The fastest Saturday year is #{fast[:y]}, at #{clock(fast[:sat])}.")
    end
    years.select { _1[:n] < 100 && _1[:y] != year }.each { notes << "#{_1[:y]} holds only #{plural(_1[:n], "solve")}." }
    target = (lifetime / 1000 + 1) * 1000
    notes << "#{plural(target - lifetime, "more puzzle")} #{target - lifetime == 1 ? "makes" : "make"} #{num(target)}."
    notes.join(" ")
  end

  def chart_data
    {
      days: days.map {|d, s| [d.iso8601, s, @by_date[d]&.seconds || @puzzles[d]&.solve_seconds] },
      streak: year_streaks.first&.then { [_1.begin.iso8601, _1.end.iso8601] },
      weekdays:, hours:, years:,
      months: months.map { _1.slice(:label, :seconds, :partial) },
    }
  end

  # Script-safe, so a stray "</script>" in the data can't close the tag.
  def chart_json = JSON.generate(chart_data, script_safe: true)

  # The crossword enumeration for an answer: "6:32" is (1,2).
  def enum(answer) = "(#{answer.to_s.split(/[:,]/).map(&:size).join(",")})"

  def clock(seconds)
    s = seconds.round
    h, rest = s.divmod(3600)
    m, sec = rest.divmod(60)
    h.positive? ? format("%d:%02d:%02d", h, m, sec) : format("%d:%02d", m, sec)
  end

  def duration(seconds)
    h, m = (seconds / 60).round.divmod(60)
    h.positive? ? "#{h} h #{m} m" : "#{m} m"
  end

  def hour12(h) = [h % 12 == 0 ? 12 : h % 12, h < 12 ? "a.m." : "p.m."]
  def hour_name(h) = hour12(h).join(" ")
  def day(d) = d.strftime("%b %-d")
  def short_day(d) = d.strftime("%a %b %-d")
  def long_day(d) = d.strftime("%A, %B %-d")
  def full_day(d) = d.strftime("%B %-d, %Y")
  def num(n) = n.to_s.reverse.scan(/\d{1,3}/).join(",").reverse
  def plural(n, word) = "#{num(n)} #{word}#{"s" unless n == 1}"

  def sentence(words)
    words.size <= 2 ? words.join(" and ") : "#{words[0..-2].join(", ")}, and #{words.last}"
  end

  private

  def on(wday) = wday ? @solves.select { _1.date.wday == wday } : @solves

  def median(values)
    return nil if values.empty?

    s = values.sort
    s.size.odd? ? s[s.size / 2] : (s[s.size / 2 - 1] + s[s.size / 2]) / 2.0
  end
end
