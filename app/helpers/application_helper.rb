# frozen_string_literal: true

require 'bbb_api'

module ApplicationHelper
  include BbbApi

  def omniauth_bbbltibroker_url(path = nil)
    url = Rails.configuration.omniauth_site[:bbbltibroker]
    url += Rails.configuration.omniauth_root[:bbbltibroker] if Rails.configuration.omniauth_root[:bbbltibroker].present?
    url += path unless path.nil?
    url
  end

  def omniauth_client_token(lti_broker_url)
    oauth_options = {
      grant_type: 'client_credentials',
      client_id: Rails.configuration.omniauth_key[:bbbltibroker],
      client_secret: Rails.configuration.omniauth_secret[:bbbltibroker],
      scope: 'api'
    }
    response = RestClient.post("#{lti_broker_url}/oauth/token", oauth_options)
    JSON.parse(response)['access_token']
  end

  def omniauth_provider?(code)
    provider = code.to_s
    OmniAuth.strategies.each do |strategy|
      return true if provider.downcase == strategy.to_s.demodulize.downcase
    end
    false
  end

  def can_edit?(user, resource)
    Abilities.can?(user, :edit, resource)
  end

  def elos_analytics_enabled?(room)
    return false if Rails.configuration.elos_analytics_launch_url.blank?

    @elos_analytics_enabled_by_consumer_key ||= {}
    consumer_key = room.consumer_key
    return @elos_analytics_enabled_by_consumer_key[consumer_key] if @elos_analytics_enabled_by_consumer_key.key?(consumer_key)

    config = ConsumerConfig.find_by(key: consumer_key)
    @elos_analytics_enabled_by_consumer_key[consumer_key] = config.present? && config.allow_elos_analytics?
  end

  def can_download_recording?(user, resource)
    Abilities.can?(user, :download_presentation_video, resource)
  end

  def can_create_scheduled_meeting?(user, room)
    Abilities.can?(user, :create_scheduled_meeting, room)
  end

  def can_manage_scheduled_meeting?(user, meeting)
    Abilities.can?(user, :manage_scheduled_meeting, meeting)
  end

  def allow_student_scheduling?(room)
    Abilities.allow_student_scheduling?(room)
  end

  def ai_artifacts_enabled?(room)
    @ai_artifacts_enabled_by_consumer_key ||= {}
    consumer_key = room.consumer_key

    return @ai_artifacts_enabled_by_consumer_key[consumer_key] if @ai_artifacts_enabled_by_consumer_key.key?(consumer_key)

    config = ConsumerConfig.find_by(key: consumer_key)
    @ai_artifacts_enabled_by_consumer_key[consumer_key] = config.present? && config.allow_ai_artifacts?
  end

  # Icon shows if: user can edit, AI enabled, suggestion not applied/declined, and
  # artifacts were requested at some point
  def ai_naming_suggestion_offered?(user, room, meeting)
    return false unless ai_documents_enabled?(user, room, internal_meeting_date(meeting[:internalMeetingID]))
    return false if ai_naming_applied?(meeting) || meeting_metadata(meeting, :'ai-naming-declined') == 'true'

    ai_naming_suggestion_cached?(meeting) || waiting_for_ai_naming_suggestion?(meeting)
  end

  # Decides whether the suggestion of a meeting that asked for its artifacts is still
  # worth waiting for. The waiting deadline is the lifetime of the context the callback
  # is matched by: past it no callback could clear the mark any more either, so 
  # there would be nothing left to wait for
  def waiting_for_ai_naming_suggestion?(meeting)
    requested_at = metadata_text(meeting_metadata(meeting, :'ai-artifacts-requested'))
    return false if requested_at.nil?

    requested_at = begin
      Time.zone.parse(requested_at)
    rescue ArgumentError
      nil
    end
    return false if requested_at.nil?

    requested_at > Rails.application.config.llm_artifact_cache_ttl.seconds.ago
  end

  def ai_naming_applied?(meeting)
    meeting_metadata(meeting, :'ai-naming-applied') == 'true'
  end

  # Whether a suggestion is cached in the meeting metadata
  def ai_naming_suggestion_cached?(meeting)
    metadata_text(meeting_metadata(meeting, :'ai-naming-suggested-title')).present?
  end

  # Returns the applied AI description, or falls back to the scheduled one
  def meeting_description(meeting, recording = nil)
    applied = metadata_text(meeting_metadata(meeting, :description))
    return applied if applied.present?

    metadata_text(recording&.dig(:metadata, :'bbb-recording-description'))
  end

  def meeting_metadata(meeting, key)
    meeting[:metadata].present? ? meeting[:metadata][key] : nil
  end

  # The API answers an empty metadata with an empty hash, not with an empty string
  def metadata_text(value)
    value.is_a?(String) ? value.presence : nil
  end

  # Whether the AI documents of a meeting can be offered, from the permission of the
  # user, the configuration of the consumer and the date the feature was released
  #
  # @param date [Date] when the meeting happened, nil when it is not known
  def ai_documents_enabled?(user, room, date)
    return false unless Abilities.full_permission?(user) && ai_artifacts_enabled?(room)

    # the config falls back to an empty string, not to nil, when the env is not set
    release_date = Rails.configuration.ai_artifacts_release_date
    return true if release_date.blank?
    # A meeting whose date we don't know stays out
    return false if date.nil?

    date >= release_date
  end

  # Nothing reports when the documents of a session are generated, so a missing one is
  # presumed to be on its way for this long after the meeting ends
  SESSION_DOCUMENTS_GENERATING_WINDOW = 30.minutes

  # Takes the endTime and the running of the meeting as the API gives them
  def session_documents_generating?(end_timestamp, meeting_running = nil)
    return false if meeting_running.to_s == 'true' || end_timestamp.blank?

    ended_at = timestamp_to_time(end_timestamp)
    return false if ended_at.nil?

    ended_at > SESSION_DOCUMENTS_GENERATING_WINDOW.ago
  end

  # The timestamps of meetings and recordings come both in seconds and in milliseconds
  def timestamp_to_time(timestamp)
    return nil if timestamp.blank?

    timestamp = timestamp.to_i
    timestamp.to_s.length == 13 ? Time.at(timestamp / 1000.0) : Time.at(timestamp)
  end

  # The internal meeting id of BBB ends with the timestamp, in milliseconds, of when the
  # meeting was created, which is the only source for its date when it has no recording
  def internal_meeting_date(internal_meeting_id)
    timestamp = internal_meeting_id.to_s.split('-').last
    return nil unless timestamp&.match?(/\A\d{13}\z/)

    timestamp_to_time(timestamp)&.to_date
  end

  # For a while after a recording is deleted the cache in front of the API keeps
  # answering with it, alternating between saying it is gone and saying it is still
  # published depending on which of its instances takes the request, so a deletion of
  # ours is remembered and wins over an answer that still lists the recording. Deleting
  # is one-way, so a recording never legitimately comes back
  RECORDING_DELETED_TTL = 5.minutes

  def remember_recording_deleted(record_id)
    Rails.cache.write(recording_deleted_key(record_id), true, expires_in: RECORDING_DELETED_TTL)
  end

  def recording_deleted?(recording)
    return false if recording.blank?

    recording[:state] == 'deleted' ||
      Rails.cache.read(recording_deleted_key(recording[:recordID])).present?
  end

  def recording_deleted_key(record_id)
    "recording_deleted_#{record_id}"
  end

  # The day the recording expires. Nil while no retention policy applies to it, which is
  # what the server answers with today.
  #
  # The API sends a day, not an instant: the epoch of its midnight in UTC. Read in any
  # zone behind UTC that instant falls on the day before, so the day is taken in UTC and
  # kept as a date -- it is the same day for everyone, wherever they are reading from
  def recording_expiration_date(recording)
    return nil if recording.blank?

    timestamp_to_time(recording[:expirationDate])&.utc&.to_date
  end

  # The recording is still there on the day it expires: it goes on the day after
  def recording_expired?(recording)
    expiration = recording_expiration_date(recording)

    expiration.present? && expiration < Time.zone.today
  end

  # Only while the recording is still there: one that already expired is not about to
  def recording_expiring_soon?(recording)
    expiration = recording_expiration_date(recording)

    expiration.present? && expiration >= Time.zone.today &&
      expiration <= 7.days.from_now.to_date
  end

  # The playback of a recording that can be downloaded as a file, when the API gave any
  def download_format(recording)
    recording[:playbacks].to_a.find { |p| p[:type] == 'video' || p[:type] == 'presentation_video' }
  end

  # Whether the recording has a file to offer, or will have one shortly. A hidden
  # recording has none, and BBB answers with no playbacks for it just as it does while
  # the recording is still being worked on, so the state is what tells them apart
  def recording_offers_download?(recording)
    return false if recording.blank? || %w[deleted unpublished].include?(recording[:state])

    download_format(recording).blank? || recording[:published].present?
  end

  def show_terms_use_message?(resource)
    config = ConsumerConfig.find_by(key: resource[:consumer_key])
    config.present? && config[:message_reference_terms_use]
  end

  def hide_disable_external_link?(resource)
    config = ConsumerConfig.find_by(key: resource[:consumer_key])
    config.present? && config[:force_disable_external_link]
  end

  def hide_recordings_history?(resource)
    config = ConsumerConfig.find_by(key: resource[:consumer_key])
    config.present? && config[:hide_recordings_history] && !(@user.present? && Abilities.full_permission?(@user))
  end

  def show_external_widget?(resource)
    key = ConsumerConfig.find_by(key: resource[:consumer_key])
    key.present? && key[:external_widget]
  end

  def render_external_widget(resource)
    key = ConsumerConfig.find_by(key: resource[:consumer_key])
    key.external_widget.html_safe
  end

  def self.get_shared_secret_guid(resource)
    key = ConsumerConfig.find_by(key: resource[:consumer_key])&.server
    return nil if key.nil?
    key[:shared_secret_guid]
  end

  def session_token_url
    create_session_token_url if respond_to?(:create_session_token_url)
  end

  def theme_defined?
    !Rails.configuration.theme.blank?
  end

  def app_theme
    Rails.configuration.theme
  end

  def device_type?
    agent = request.user_agent
    return "tablet" if agent =~ /(tablet|ipad)|(android(?!.*mobile))/i
    return "mobile" if agent =~ /Mobile/
    return "desktop"
  end

  def theme_class
    "theme-#{Rails.configuration.theme}" if theme_defined?
  end

  def options_for_tooltip(title, options={})
    options.merge!(:title => title,
                   :class => "tooltipped " + (options[:class] || ""),
                   :"data-placement" => options[:"data-placement"] || "top")
  end

  def showable_password_field(form, attribute, options = {})
    value = form.object.try(attribute) unless options[:autofill] == 'off'
    input_id = options[:id] || "#{form.object_name}_#{attribute}"

    input_options = options.merge({
      type: 'password',
      value: value,
      id: input_id,
      class: "#{options[:class]} showable-password"
    })

    field = form.text_field(attribute, input_options)

    ico_show = icon_show_recording(class: 'showable-password-show')
    ico_hide = icon_hide_recording(class: 'showable-password-hide', style: 'display: none;')

    content_tag(:div, field + ico_show + ico_hide, class: 'showable-password-wrapper')
  end

end
