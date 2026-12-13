# frozen_string_literal: true

RSpec.describe Sweepers::DailyPost do
  describe '#run' do
    context 'when today is released, has a leaf and is not yet posted' do
      it "posts the leaf with a card and no image, and returns the post's address" do
        bluesky = bluesky_double
        allow(bluesky).to receive(:login).with('app-pass')
        allow(bluesky).to receive(:create_post) do |record|
          expect(record['text']).to eq('All statement is overstatement.')
          expect(record.dig('embed', 'external')).to eq('uri' => 'https://sweeperscalendar.com', 'title' => 'The Sweepers Calendar',
                                                        'description' => 'Monday, 16 November 2026')
          { 'uri' => 'at://did:plc:calendar/app.bsky.feed.post/3abc', 'cid' => 'bafyrei' }
        end
        result = described_class.new(bluesky, http: site_http).run(today: Date.new(2026, 11, 16), dry_run: false, app_password: 'app-pass')
        expect(result.status).to eq(:posted)
        expect(result.url).to eq('https://bsky.app/profile/sweeperscalendar.com/post/3abc')
        expect(bluesky).to have_received(:create_post).once
      end
    end

    context 'when given a card image' do
      it 'uploads it and adds it to the card' do
        Dir.mktmpdir do |dir|
          image = File.join(dir, 'card.jpg')
          File.binwrite(image, "\xFF\xD8\xFFcard")
          bluesky = bluesky_double
          thumb = { '$type' => 'blob', 'ref' => { '$link' => 'bafkrei-card' } }
          allow(bluesky).to receive(:login)
          allow(bluesky).to receive(:upload_blob).with("\xFF\xD8\xFFcard".b, 'image/jpeg').and_return(thumb)
          allow(bluesky).to receive(:create_post) { |record|
            expect(record.dig('embed', 'external', 'thumb')).to eq(thumb)
            { 'uri' => 'at://did:plc:calendar/app.bsky.feed.post/3abc' }
          }
          described_class.new(bluesky, http: site_http, card_image: image)
                         .run(today: Date.new(2026, 11, 16), dry_run: false, app_password: 'app-pass')
          expect(bluesky).to have_received(:upload_blob).once
        end
      end
    end

    context 'when it is a dry run' do
      it 'returns the post it would make, and signs in to nothing and writes nothing' do
        bluesky = bluesky_double
        result = described_class.new(bluesky, http: site_http).run(today: Date.new(2026, 11, 16), dry_run: true)
        expect(result.status).to eq(:would_post)
        expect(result.post.text).to eq('All statement is overstatement.')
        expect(result.post.card_description).to eq('Monday, 16 November 2026')
      end
    end

    context 'when the account already posted today' do
      it 'posts nothing and points to the existing post' do
        existing = { 'uri' => 'at://did:plc:calendar/app.bsky.feed.post/3old' }
        bluesky = bluesky_double(posted_today: [existing])
        result = described_class.new(bluesky, http: site_http).run(today: Date.new(2026, 11, 16), dry_run: false, app_password: 'app-pass')
        expect(result.status).to eq(:skipped)
        expect(result.message).to include('already posted today')
        expect(result.url).to eq('https://bsky.app/profile/sweeperscalendar.com/post/3old')
      end
    end

    context 'when the live release is not for today' do
      it 'posts nothing and says why, without reading the leaf or the feed' do
        http = instance_double(Sweepers::HTTP)
        allow(http).to receive(:get_json).with('https://sweeperscalendar.com/release.json', fresh_query, not_found: :raise)
                                         .and_return('date' => '2026-11-15', 'day_of_year' => 320)
        result = described_class.new(bluesky_double, http: http).run(today: Date.new(2026, 11, 16), dry_run: false)
        expect(result.status).to eq(:skipped)
        expect(result.message).to eq("The live release is for 2026-11-15, not today (2026-11-16), so there's nothing to post yet.")
      end
    end

    context 'when today has no leaf' do
      it 'posts nothing and says why' do
        http = site_http(leaf: nil)
        result = described_class.new(bluesky_double, http: http).run(today: Date.new(2026, 11, 16), dry_run: false)
        expect(result.status).to eq(:skipped)
        expect(result.message).to eq("Today (2026-11-16, day 321) has no leaf, so there's nothing to post.")
      end
    end

    context 'when posting with no app password' do
      it 'raises before signing in' do
        run = -> { described_class.new(bluesky_double, http: site_http).run(today: Date.new(2026, 11, 16), dry_run: false) }
        expect(&run).to raise_error(Sweepers::Bluesky::Error, /no app password/)
      end
    end
  end

  # sweepers-editor#139. "Now" is noon UTC on 2026-11-16 (day 321); yesterday is day 320.
  describe '#check' do
    context 'when yesterday and today were both posted' do
      it 'is ok and lists the days it checked' do
        result = check(feed('2026-11-15', '2026-11-16'), check_http)
        expect(result.status).to eq(:ok)
        expect(result.message).to eq('@sweeperscalendar.com posted every day checked (2026-11-15, 2026-11-16).')
      end
    end

    context 'when today was released over an hour ago and not posted' do
      it 'is missing today' do
        result = check(feed('2026-11-15'), check_http)
        expect(result.status).to eq(:missing)
        expect(result.message).to eq('@sweeperscalendar.com has no post for 2026-11-16, which has a leaf.')
      end
    end

    context 'when yesterday was not posted' do
      it 'is missing yesterday, so a check started a day late still sees it' do
        result = check(feed('2026-11-16'), check_http)
        expect(result.status).to eq(:missing)
        expect(result.message).to eq('@sweeperscalendar.com has no post for 2026-11-15, which has a leaf.')
      end
    end

    context 'when today was released exactly an hour ago and not posted' do
      it 'is missing today, so the grace is one hour and no more' do
        result = check(feed('2026-11-15'), check_http(released_at: '2026-11-16T11:00:00Z'))
        expect(result.status).to eq(:missing)
        expect(result.message).to eq('@sweeperscalendar.com has no post for 2026-11-16, which has a leaf.')
      end
    end

    context 'when neither day was posted' do
      it 'is missing both, and names both' do
        result = check(feed, check_http)
        expect(result.status).to eq(:missing)
        expect(result.message).to eq('@sweeperscalendar.com has no post for 2026-11-15 or 2026-11-16, which both have leaves.')
      end
    end

    context 'when today was released less than an hour ago' do
      it "doesn't expect today's post yet" do
        result = check(feed('2026-11-15'), check_http(released_at: '2026-11-16T11:30:00Z'))
        expect(result.status).to eq(:ok)
        expect(result.message).to eq('@sweeperscalendar.com posted every day checked (2026-11-15).')
      end
    end

    context "when today's release hasn't run yet" do
      it 'checks only yesterday' do
        result = check(feed('2026-11-15'), check_http(date: '2026-11-15', released_at: '2026-11-15T14:00:00Z'))
        expect(result.status).to eq(:ok)
        expect(result.message).to include('(2026-11-15)')
      end
    end

    context 'when an unposted day has no leaf' do
      it "doesn't count it" do
        result = check(feed('2026-11-15'), check_http(leaves: [320]))
        expect(result.status).to eq(:ok)
      end
    end

    context 'when the live release is older than yesterday' do
      it 'is missing, because the release has stopped' do
        result = check(feed, check_http(date: '2026-11-14', released_at: '2026-11-14T00:10:00Z'))
        expect(result.status).to eq(:missing)
        expect(result.message).to eq('The live release is for 2026-11-14, so no release has run since. ' \
                                     'Nothing can be posted until one does.')
      end
    end
  end

  def check(bluesky, http)
    described_class.new(bluesky, http: http).check(now: Time.utc(2026, 11, 16, 12))
  end

  # The live site for #check: release.json for a date and release time, and
  # which of days 320 and 321 have leaves.
  def check_http(date: '2026-11-16', released_at: '2026-11-16T00:10:00Z', leaves: [320, 321])
    http = instance_double(Sweepers::HTTP)
    allow(http).to receive(:get_json).with('https://sweeperscalendar.com/release.json', fresh_query, not_found: :raise)
                                     .and_return('date' => date, 'released_at' => released_at)
    [320, 321].each do |day|
      allow(http).to receive(:get_json).with("https://sweeperscalendar.com/leaves/#{day}.json", fresh_query, not_found: :nil)
                                       .and_return(leaves.include?(day) ? { 'day_of_year' => day } : nil)
    end
    http
  end

  # A Bluesky client whose account posted on the given ISO dates.
  def feed(*posted)
    bluesky = instance_double(Sweepers::Bluesky, handle: 'sweeperscalendar.com')
    allow(bluesky).to receive(:posts_on) { |date| posted.include?(date.iso8601) ? [{ 'uri' => 'at://post' }] : [] }
    bluesky
  end

  # Every site fetch carries a ?fresh= query, so it gets past the CDN's cache.
  # A fetch without one matches no stub and fails the example.
  def fresh_query
    hash_including(fresh: kind_of(Integer))
  end

  # The live site for 2026-11-16 (day 321), with today's leaf or none.
  def site_http(leaf: { 'day_of_year' => 321, 'html' => "<p>All statement is overstatement.</p>\n" })
    http = instance_double(Sweepers::HTTP)
    allow(http).to receive(:get_json).with('https://sweeperscalendar.com/release.json', fresh_query, not_found: :raise)
                                     .and_return('date' => '2026-11-16', 'day_of_year' => 321)
    allow(http).to receive(:get_json).with('https://sweeperscalendar.com/leaves/321.json', fresh_query, not_found: :nil).and_return(leaf)
    http
  end

  # A Bluesky client that has no post today, unless told otherwise. Any call not
  # stubbed (login, upload_blob, create_post) fails the example, so a test that
  # doesn't stub upload_blob also proves no image is uploaded.
  def bluesky_double(posted_today: [])
    bluesky = instance_double(Sweepers::Bluesky, handle: 'sweeperscalendar.com')
    allow(bluesky).to receive(:posts_on).with(Date.new(2026, 11, 16)).and_return(posted_today)
    bluesky
  end
end
