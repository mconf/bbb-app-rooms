require 'rails_helper'

RSpec.describe ApplicationHelper, type: :helper do
  describe '#session_documents_generating?' do
    let(:window) { ApplicationHelper::SESSION_DOCUMENTS_GENERATING_WINDOW }

    # The API gives the timestamps of meetings in milliseconds
    def ms(time)
      (time.to_f * 1000).to_i
    end

    it 'presumes the documents are coming right after the meeting ends' do
      expect(helper.session_documents_generating?(ms(1.minute.ago))).to be true
    end

    it 'still presumes it just before the window closes' do
      expect(helper.session_documents_generating?(ms((window - 1.minute).ago))).to be true
    end

    it 'gives up once the window has passed' do
      expect(helper.session_documents_generating?(ms((window + 1.minute).ago))).to be false
    end

    it 'gives up on a meeting from another day' do
      expect(helper.session_documents_generating?(ms(2.days.ago))).to be false
    end

    it 'presumes nothing while the meeting is still running' do
      expect(helper.session_documents_generating?(ms(1.minute.ago), 'true')).to be false
    end

    it 'presumes nothing without an end time' do
      expect(helper.session_documents_generating?(nil)).to be false
      expect(helper.session_documents_generating?('')).to be false
    end

    it 'reads a timestamp in seconds too' do
      expect(helper.session_documents_generating?(1.minute.ago.to_i)).to be true
      expect(helper.session_documents_generating?(2.days.ago.to_i)).to be false
    end
  end

  describe '#recording_deleted?' do
    let(:recording) { { recordID: 'abc-123', state: 'published' } }

    # the test environment caches into a NullStore, which would drop what is remembered
    before { allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new) }

    it 'takes the state of the recording when BBB says it is gone' do
      expect(helper.recording_deleted?(recording.merge(state: 'deleted'))).to be true
    end

    it 'has nothing to say about a recording BBB still lists' do
      expect(helper.recording_deleted?(recording)).to be false
    end

    it 'remembers a deletion of ours and keeps it through a stale answer' do
      helper.remember_recording_deleted('abc-123')

      expect(helper.recording_deleted?(recording)).to be true
    end

    it 'remembers one recording without touching another' do
      helper.remember_recording_deleted('abc-123')

      expect(helper.recording_deleted?(recordID: 'other-456', state: 'published')).to be false
    end

    it 'has nothing to say without a recording' do
      expect(helper.recording_deleted?(nil)).to be false
    end
  end

  describe 'the expiration of a recording' do
    # The window the helper warns in, the same one the Portal uses
    let(:warning) { 7.days }

    # The API gives the expiration as a day: the epoch, in seconds, of its midnight UTC
    def recording_expiring_on(date)
      { recordID: 'abc-123', expirationDate: date.to_date.to_time(:utc).to_i.to_s }
    end

    describe '#recording_expired?' do
      it 'is true once the day has passed' do
        expect(helper.recording_expired?(recording_expiring_on(1.day.ago))).to be true
      end

      it 'is false on the day itself: the recording goes on the day after' do
        expect(helper.recording_expired?(recording_expiring_on(Time.zone.today))).to be false
      end

      it 'is false while the day is ahead' do
        expect(helper.recording_expired?(recording_expiring_on(1.day.from_now))).to be false
      end

      it 'is false without a date, which is what a server with no retention answers' do
        expect(helper.recording_expired?(recordID: 'abc-123')).to be false
        expect(helper.recording_expired?(recordID: 'abc-123', expirationDate: '')).to be false
      end

      it 'is false without a recording' do
        expect(helper.recording_expired?(nil)).to be false
      end
    end

    describe '#recording_expiring_soon?' do
      it 'warns inside the window' do
        expect(helper.recording_expiring_soon?(recording_expiring_on(1.day.from_now))).to be true
      end

      it 'warns on the last day of the window' do
        expect(helper.recording_expiring_soon?(recording_expiring_on(warning.from_now))).to be true
      end

      it 'warns on the day of the expiration itself' do
        expect(helper.recording_expiring_soon?(recording_expiring_on(Time.zone.today))).to be true
      end

      it 'says nothing while the day is further away' do
        expect(helper.recording_expiring_soon?(recording_expiring_on(warning.from_now + 1.day))).to be false
      end

      it 'says nothing about a recording that already expired: it is no longer about to' do
        expect(helper.recording_expiring_soon?(recording_expiring_on(1.day.ago))).to be false
      end

      it 'says nothing without a date' do
        expect(helper.recording_expiring_soon?(recordID: 'abc-123')).to be false
      end
    end

    describe '#recording_expiration_date' do
      # The epoch the API sends is the midnight of the day in UTC, so reading it in a
      # zone behind UTC used to land on the day before
      it 'keeps the day the API sent, read from a zone behind UTC' do
        recording = recording_expiring_on(Date.new(2027, 1, 28))

        Time.use_zone('Brasilia') do
          expect(helper.recording_expiration_date(recording)).to eq(Date.new(2027, 1, 28))
        end
      end

      it 'reads a timestamp in milliseconds too' do
        date = Date.new(2027, 1, 28)
        epoch_ms = (date.to_time(:utc).to_f * 1000).to_i

        expect(helper.recording_expiration_date(recordID: 'a', expirationDate: epoch_ms.to_s)).to eq(date)
      end
    end
  end

  describe '#internal_meeting_date' do
    it 'reads the date from the timestamp the id ends with' do
      expect(helper.internal_meeting_date('abc123-1786727361386'))
        .to eq(Time.at(1786727361.386).to_date)
    end

    it 'has no date for an id that does not end with one' do
      expect(helper.internal_meeting_date('abc123')).to be_nil
      expect(helper.internal_meeting_date('abc123-notatimestamp')).to be_nil
      expect(helper.internal_meeting_date(nil)).to be_nil
    end
  end

  describe '#ai_documents_enabled?' do
    let(:user) { double('user') }
    let(:room) { double('room') }

    before do
      allow(Abilities).to receive(:full_permission?).with(user).and_return(true)
      allow(helper).to receive(:ai_artifacts_enabled?).with(room).and_return(true)
      allow(Rails.configuration).to receive(:ai_artifacts_release_date).and_return(Date.new(2026, 6, 11))
    end

    it 'offers the documents of a meeting held after the release' do
      expect(helper.ai_documents_enabled?(user, room, Date.new(2026, 6, 12))).to be true
    end

    it 'offers them on the day of the release' do
      expect(helper.ai_documents_enabled?(user, room, Date.new(2026, 6, 11))).to be true
    end

    it 'keeps them off a meeting held before the release' do
      expect(helper.ai_documents_enabled?(user, room, Date.new(2026, 6, 10))).to be false
    end

    it 'keeps them off a meeting whose date is unknown' do
      expect(helper.ai_documents_enabled?(user, room, nil)).to be false
    end

    it 'offers them for any date when no release date is set' do
      allow(Rails.configuration).to receive(:ai_artifacts_release_date).and_return(nil)

      expect(helper.ai_documents_enabled?(user, room, Date.new(2020, 1, 1))).to be true
      expect(helper.ai_documents_enabled?(user, room, nil)).to be true
    end

    # the config falls back to an empty string, not to nil, when the env is not set
    it 'offers them for any date when the release date is empty' do
      allow(Rails.configuration).to receive(:ai_artifacts_release_date).and_return('')

      expect(helper.ai_documents_enabled?(user, room, Date.new(2020, 1, 1))).to be true
      expect(helper.ai_documents_enabled?(user, room, nil)).to be true
    end

    it 'keeps them off a user without full permission' do
      allow(Abilities).to receive(:full_permission?).with(user).and_return(false)

      expect(helper.ai_documents_enabled?(user, room, Date.new(2026, 6, 12))).to be false
    end

    it 'keeps them off a consumer that does not allow them' do
      allow(helper).to receive(:ai_artifacts_enabled?).with(room).and_return(false)

      expect(helper.ai_documents_enabled?(user, room, Date.new(2026, 6, 12))).to be false
    end
  end

  describe '#ai_naming_suggestion_offered?' do
    let(:user) { double('user') }
    let(:room) { double('room') }

    def meeting(metadata = {})
      { internalMeetingID: 'abc123-1786727361386', metadata: metadata }
    end

    before do
      allow(helper).to receive(:ai_documents_enabled?).and_return(true)
    end

    it 'offers the suggestion a meeting already carries' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-naming-suggested-title': 'Título' })))
        .to be true
    end

    # The icon shows while the suggestion is still being generated
    it 'offers it to a meeting that asked for its artifacts' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': 1.minute.ago.utc.iso8601 })))
        .to be true
    end

    # The callback that would clear the mark can be lost, and without a deadline the
    # listing would ask the Data API about this meeting on every load, forever
    it 'gives up waiting once no callback could arrive any more' do
      past = (Rails.application.config.llm_artifact_cache_ttl + 60).seconds.ago

      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': past.utc.iso8601 })))
        .to be false
    end

    it 'waits until the last moment before that' do
      recent = (Rails.application.config.llm_artifact_cache_ttl - 60).seconds.ago

      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': recent.utc.iso8601 })))
        .to be true
    end

    # Giving up on the wait says nothing about a suggestion that did arrive
    it 'keeps offering a suggestion it already has, however old the request' do
      past = (Rails.application.config.llm_artifact_cache_ttl + 60).seconds.ago

      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({
        'ai-naming-suggested-title': 'Título', 'ai-artifacts-requested': past.utc.iso8601
      }))).to be true
    end

    it 'offers nothing for a mark it cannot read' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': 'true' })))
        .to be false
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': '' })))
        .to be false
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': {} })))
        .to be false
    end

    it 'offers nothing to a meeting that never asked for them' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting)).to be false
    end

    it 'offers nothing once the suggestion was applied' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({
        'ai-naming-suggested-title': 'Título', 'ai-naming-applied': 'true'
      }))).to be false
    end

    it 'offers nothing once the suggestion was declined' do
      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({
        'ai-naming-suggested-title': 'Título', 'ai-naming-declined': 'true'
      }))).to be false
    end

    it 'offers nothing when the AI documents are off' do
      allow(helper).to receive(:ai_documents_enabled?).and_return(false)

      expect(helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-naming-suggested-title': 'Título' })))
        .to be false
    end

    # The date of the meeting is what says whether it is past the release
    it 'takes the date of the meeting from its internal id' do
      expect(helper).to receive(:ai_documents_enabled?)
        .with(user, room, Time.at(1786727361.386).to_date).and_return(true)

      helper.ai_naming_suggestion_offered?(user, room, meeting({ 'ai-artifacts-requested': 1.minute.ago.utc.iso8601 }))
    end
  end

  describe '#ai_naming_suggestion_cached?' do
    it 'finds the title the callback stored' do
      expect(helper.ai_naming_suggestion_cached?({ metadata: { 'ai-naming-suggested-title': 'Título' } }))
        .to be true
    end

    it 'finds none on a meeting without one' do
      expect(helper.ai_naming_suggestion_cached?({ metadata: {} })).to be false
      expect(helper.ai_naming_suggestion_cached?({})).to be false
    end

    # The API answers an empty metadata with an empty hash, not with an empty string
    it 'takes an empty metadata for no title' do
      expect(helper.ai_naming_suggestion_cached?({ metadata: { 'ai-naming-suggested-title': {} } }))
        .to be false
    end
  end

  describe '#meeting_description' do
    let(:recording) { { metadata: { 'bbb-recording-description': 'Descrição agendada' } } }

    it 'shows the description the suggestion applied' do
      meeting = { metadata: { description: 'Descrição da IA' } }

      expect(helper.meeting_description(meeting, recording)).to eq('Descrição da IA')
    end

    it 'falls back to the one the meeting was scheduled with' do
      expect(helper.meeting_description({ metadata: {} }, recording)).to eq('Descrição agendada')
    end

    it 'has nothing to show without either of them' do
      expect(helper.meeting_description({ metadata: {} }, { metadata: {} })).to be_nil
      expect(helper.meeting_description({ metadata: {} })).to be_nil
    end

    it 'falls back when the applied description is empty' do
      meeting = { metadata: { description: {} } }

      expect(helper.meeting_description(meeting, recording)).to eq('Descrição agendada')
    end
  end

  describe '#metadata_text' do
    it 'takes the text of a metadata that has one' do
      expect(helper.metadata_text('Título')).to eq('Título')
    end

    # The API answers an empty metadata with an empty hash, not with an empty string
    it 'takes anything that is not a string for no text' do
      expect(helper.metadata_text({})).to be_nil
      expect(helper.metadata_text(nil)).to be_nil
      expect(helper.metadata_text('')).to be_nil
    end
  end

  describe '#elos_analytics_enabled?' do
    let(:enabled_config) { FactoryBot.create(:consumer_config, allow_elos_analytics: true) }
    let(:disabled_config) { FactoryBot.create(:consumer_config, allow_elos_analytics: false) }
    let(:enabled_room) { FactoryBot.create(:room, consumer_key: enabled_config.key) }
    let(:disabled_room) { FactoryBot.create(:room, consumer_key: disabled_config.key) }

    before { allow(Rails.configuration).to receive(:elos_analytics_launch_url).and_return('http://dash.test/launch') }

    it 'is on for an institution that was enabled on the broker' do
      expect(helper.elos_analytics_enabled?(enabled_room)).to be true
    end

    it 'is off for an institution that was not' do
      expect(helper.elos_analytics_enabled?(disabled_room)).to be false
    end

    # Every room starts here: the column is off until a launch turns it on
    it 'is off for a room whose consumer was never configured' do
      expect(helper.elos_analytics_enabled?(FactoryBot.create(:room, consumer_key: 'never-seen'))).to be false
    end

    # A link with nowhere to go is worse than no link
    it 'is off for everyone while there is nowhere to send people' do
      allow(Rails.configuration).to receive(:elos_analytics_launch_url).and_return('')

      expect(helper.elos_analytics_enabled?(enabled_room)).to be false
    end
  end
end
