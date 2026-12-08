require "date"
require "json"
require "net/http"

class NYT
  API = "https://www.nytimes.com/svc"

  ATTEMPTS = 4

  ProbablyNotAuthed = Class.new(StandardError)
  APIError = Class.new(StandardError)
  NotFound = Class.new(APIError)

  # Raised when there is nothing to save for a date: either the NYT hasn't
  # published a crossword for it, or the crossword is published but unstarted,
  # so it has no solve state yet. Callers that walk a range of dates should
  # treat this as "come back later" rather than as a failure.
  PuzzleNotFound = Class.new(StandardError)

  def initialize(nyt_s)
    @nyt_s = nyt_s
  end

  def fetch(date)
    id = puzzle_id(date)

    resp = get("games/state/crossword_daily/latests?puzzle_ids=#{id}")
    states = JSON.parse(resp.body).fetch("states")
    state = states.find {|s| s.fetch("puzzle_id").to_s == id.to_s }
    if state.nil?
      raise PuzzleNotFound,
        "The #{date} crossword (puzzle #{id}) has no saved state. " \
        "Solve it, then fetch the date again."
    end

    state.fetch("game_data")
  end

  private

  def get(path)
    uri = URI("#{API}/#{path}")

    resp, attempts = nil, 0
    loop do
      sleep(2**attempts) if attempts > 0
      attempts += 1
      resp = Net::HTTP.get_response(uri, {cookie: "NYT-S=#@nyt_s"})
      break unless resp.is_a?(Net::HTTPServerError) && attempts < ATTEMPTS
    end

    if resp.code == "403"
      raise ProbablyNotAuthed,
        "The NYT returned HTTP 403 for #{uri.path}. " \
        "The NYT-S cookie is likely invalid or expired; run `rake cookie` to refresh it."
    end
    if resp.code == "404"
      raise NotFound, "GET #{uri} returned HTTP 404: #{resp.body.to_s.strip[0, 200]}"
    end
    unless resp.is_a?(Net::HTTPSuccess)
      raise APIError,
        "GET #{uri} returned HTTP #{resp.code} after #{attempts} attempt(s): #{resp.body.to_s.strip[0, 200]}"
    end

    resp
  end

  def puzzle_id(date)
    resp = get("crosswords/v6/puzzle/daily/#{date.iso8601}.json")
    JSON.parse(resp.body).fetch("id")
  rescue NotFound
    raise PuzzleNotFound, "The NYT hasn't published a crossword for #{date}."
  end
end
