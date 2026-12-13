# frozen_string_literal: true

require 'yaml'

# The posting workflow's safety rules (sweepers-editor#129), checked so an edit
# can't quietly make a push post, or a manual run post by default.
RSpec.describe 'Bluesky post workflow' do
  def workflow
    path = File.join(ROOT, '.github', 'workflows', 'bluesky-post.yml')
    YAML.safe_load_file(path, aliases: false)
  end

  # YAML 1.1 reads the bare key "on" as true.
  def triggers(data)
    data[true] || data['on']
  end

  describe 'triggers' do
    it 'runs after each Release, at 12:30 UTC or by hand, never on a push; by hand is a dry run' do
      on = triggers(workflow)
      expect(on.keys).to contain_exactly('schedule', 'workflow_run', 'workflow_dispatch')
      expect(on['schedule']).to eq([{ 'cron' => '30 12 * * *' }])
      expect(on['workflow_run']).to eq('workflows' => ['Release'], 'types' => ['completed'])
      expect(on.dig('workflow_dispatch', 'inputs', 'dry_run')).to include('type' => 'boolean', 'default' => true)
    end

    # sweepers-editor#139: a failed release left no new leaf to post.
    it 'posts after a release only when the release succeeded' do
      expect(workflow.dig('jobs', 'post', 'if'))
        .to eq("github.event_name != 'workflow_run' || github.event.workflow_run.conclusion == 'success'")
    end

    it 'posts for real from the schedule and a release, but not by hand by default' do
      run = workflow.dig('jobs', 'post', 'steps').find { |step| step['name'] == 'Post' }['run']
      expect(run).to include('if [ "$EVENT" = schedule ] || [ "$EVENT" = workflow_run ]; then dry_run=false; fi')
    end

    # Release's name is what workflow_run matches, so renaming it would silently stop the posts.
    it 'names a workflow that exists' do
      release = YAML.safe_load_file(File.join(ROOT, '.github', 'workflows', 'release.yml'), aliases: false)
      expect(release['name']).to eq('Release')
    end
  end

  # sweepers-editor#139: the missed-post alert.
  describe 'Bluesky Check' do
    def check_workflow
      YAML.safe_load_file(File.join(ROOT, '.github', 'workflows', 'bluesky-check.yml'), aliases: false)
    end

    it 'runs at 22:00 UTC or by hand, with no secrets, and fails when bin/post --check-posted does' do
      expect(triggers(check_workflow).keys).to contain_exactly('schedule', 'workflow_dispatch')
      expect(triggers(check_workflow)['schedule']).to eq([{ 'cron' => '0 22 * * *' }])
      expect(File.read(File.join(ROOT, '.github', 'workflows', 'bluesky-check.yml'))).not_to match(/secrets\./)
      expect(check_workflow['permissions']).to eq('contents' => 'read')
      run = check_workflow.dig('jobs', 'check', 'steps').find { |step| step['name'] == 'Check' }['run']
      expect(run).to include('bin/post --check-posted').and include('exit "$status"')
    end
  end

  describe 'secrets' do
    it 'gets only the app password, through the environment, and never the queue key' do
      text = File.read(File.join(ROOT, '.github', 'workflows', 'bluesky-post.yml'))
      expect(text.scan(/secrets\.\w+/).uniq).to eq(['secrets.BLUESKY_APP_PASSWORD'])
      expect(workflow.dig('jobs', 'post', 'steps').find { |step| step['name'] == 'Post' }.dig('env', 'BLUESKY_APP_PASSWORD'))
        .to eq('${{ secrets.BLUESKY_APP_PASSWORD }}')
    end
  end

  describe 'concurrency' do
    it 'runs one post at a time, separately from the release, and never cancels one midway' do
      expect(workflow['concurrency']).to eq('group' => 'bluesky-post', 'cancel-in-progress' => false)
      expect(workflow['permissions']).to eq('contents' => 'read')
    end
  end
end
