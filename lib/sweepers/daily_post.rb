# frozen_string_literal: true

require 'date'
require 'time'
require_relative 'bluesky'
require_relative 'calendar'
require_relative 'http'
require_relative 'post'

module Sweepers
  # Posts today's leaf from the live site to Bluesky, at most once a day
  # (sweepers-editor#127). It reads only what the site already serves
  # (release.json, then leaves/<day_of_year>.json), so it never needs the
  # queue's key, and it posts nothing unless all of these hold:
  #
  # - the live release is for today (UTC), so a late release posts nothing;
  # - today has a leaf;
  # - the account has no post of its own dated today (deleting that post lets a
  #   re-run post again).
  #
  # #check finds days that went unposted, for the daily missed-post alert.
  class DailyPost
    SITE = 'https://sweeperscalendar.com'
    # The link card's image, a JPEG path, or nil for a card with no image. None for
    # now: Bluesky shows a card's image as a full-width banner, and the square
    # woodcut filled the card (sweepers-editor#130). A wide image may come later.
    CARD_IMAGE = nil
    CARD_IMAGE_TYPE = 'image/jpeg'
    # How long after a release #check waits before expecting its post: the post
    # runs straight after the release, so this only covers that run.
    POST_GRACE = 3600 # seconds

    # status: :posted, :would_post (a dry run) or :skipped. post: the
    # Sweepers::Post, when there's a leaf. url: the post's bsky.app address,
    # when one exists.
    Result = Data.define(:status, :message, :post, :url)

    def initialize(bluesky, http: HTTP.new, site: SITE, card_image: CARD_IMAGE)
      @bluesky = bluesky
      @http = http
      @site = site
      @card_image = card_image
    end

    # today: the UTC date. dry_run: build and check everything, sign in and
    # write nothing. app_password: needed only to post.
    def run(today:, dry_run:, app_password: nil)
      release = site_json('release.json')
      date = Date.iso8601(release.fetch('date'))
      return skipped("The live release is for #{date}, not today (#{today}), so there's nothing to post yet.") if date != today

      day = release.fetch('day_of_year')
      leaf = site_json("leaves/#{day}.json", not_found: :nil)
      return skipped("Today (#{date}, day #{day}) has no leaf, so there's nothing to post.") unless leaf

      post = Post.from_leaf(leaf.fetch('html'), date: date)
      existing = @bluesky.posts_on(today).first
      return skipped("@#{@bluesky.handle} already posted today.", post: post, url: url_of(existing['uri'])) if existing
      return Result.new(:would_post, "Dry run: would post day #{day} as @#{@bluesky.handle}.", post, nil) if dry_run

      publish(post, day, app_password)
    end

    # Whether every recent day with a leaf was posted (sweepers-editor#139).
    # Status :ok, or :missing with what's wrong. It looks at yesterday and today
    # (UTC), so a check that GitHub starts up to a day late still sees the day
    # it was meant for. Today counts only once its release has been live for
    # POST_GRACE. A live release older than yesterday is :missing too: the
    # release itself has stopped. Reads only public data; signs in to nothing.
    def check(now:)
      today = now.utc.to_date
      release = site_json('release.json')
      date = Date.iso8601(release.fetch('date'))
      return missing("The live release is for #{date}, so no release has run since. Nothing can be posted until one does.") if date < today - 1

      released_at = Time.iso8601(release.fetch('released_at'))
      days = [today - 1, today].select { |day| day <= date }
      days.delete(today) if now - released_at < POST_GRACE
      unposted = days.select { |day| @bluesky.posts_on(day).empty? && leaf?(day) }
      return Result.new(:ok, "@#{@bluesky.handle} posted every day checked (#{days.join(', ')}).", nil, nil) if unposted.empty?

      leaves = unposted.one? ? 'which has a leaf' : 'which both have leaves'
      missing("@#{@bluesky.handle} has no post for #{unposted.join(' or ')}, #{leaves}.")
    end

    private

    # A JSON file from the live site, past the CDN's cache. Pages serves these
    # with max-age=600, and a run that starts the moment a release deploys could
    # otherwise read yesterday's release.json and skip (sweepers-editor#139).
    # Each query string is cached separately, so a new one per second is fresh.
    def site_json(path, not_found: :raise)
      @http.get_json("#{@site}/#{path}", { fresh: Time.now.to_i }, not_found: not_found)
    end

    def leaf?(date)
      !site_json("leaves/#{Calendar.day_of_year(date)}.json", not_found: :nil).nil?
    end

    def missing(message)
      Result.new(:missing, message, nil, nil)
    end

    def publish(post, day, app_password)
      raise Bluesky::Error, 'no app password given' if app_password.to_s.empty?

      @bluesky.login(app_password)
      thumb = @bluesky.upload_blob(File.binread(@card_image), CARD_IMAGE_TYPE) if @card_image
      created = @bluesky.create_post(post.record(thumb: thumb))
      Result.new(:posted, "Posted day #{day} as @#{@bluesky.handle}.", post, url_of(created.fetch('uri')))
    end

    def skipped(message, post: nil, url: nil)
      Result.new(:skipped, message, post, url)
    end

    def url_of(uri)
      Bluesky.web_url(@bluesky.handle, uri)
    end
  end
end
