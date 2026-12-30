# A WhatsApp call shown as a voice_call message. The audio runs directly between the agent's browser and
# WhatsApp; this record only follows the signalling.
class Lakchelink::Call < ApplicationRecord
  self.table_name = 'calls'

  FINAL_STATUSES = %w[completed no-answer failed rejected].freeze
  # WhatsApp stops ringing well before this, so an older ringing call only missed its end event
  RING_WINDOW = 2.minutes

  belongs_to :account, class_name: '::Account'
  belongs_to :inbox, class_name: '::Inbox'
  belongs_to :conversation, class_name: '::Conversation'
  belongs_to :contact, class_name: '::Contact', optional: true
  belongs_to :message, class_name: '::Message', optional: true
  belongs_to :accepted_by_agent, class_name: '::User', optional: true
  has_one_attached :recording

  enum :provider, { twilio: 0, whatsapp: 1 }
  enum :direction, { incoming: 0, outgoing: 1 }

  validates :status, inclusion: { in: ['ringing', 'in-progress', *FINAL_STATUSES] }

  scope :ringing_for, lambda { |user|
    incoming.where(status: 'ringing', created_at: RING_WINDOW.ago..).where("ring_state -> 'user_ids' @> ?", [user.id].to_json)
  }

  def self.start!(conversation:, sender:, provider_call_id:, direction:, **attributes)
    ring_state = attributes[:ring_state] || {}
    transaction do
      message = conversation.messages.create!(
        account_id: conversation.account_id, inbox_id: conversation.inbox_id, message_type: direction, content_type: :voice_call,
        sender: sender, content: I18n.t('conversations.messages.voice_call.whatsapp'),
        content_attributes: { data: message_data('ringing', ring_state) }
      )
      create!(account_id: conversation.account_id, inbox_id: conversation.inbox_id, conversation: conversation, contact_id: conversation.contact_id,
              message: message, provider: :whatsapp, provider_call_id: provider_call_id, direction: direction, **attributes)
    end
  end

  def self.message_data(status, ring_state)
    { status: status, ring_user_ids: ring_state['user_ids'].to_a, dismissed_user_ids: ring_state['dismissed_user_ids'].to_a }.stringify_keys
  end

  def final?
    FINAL_STATUSES.include?(status)
  end

  # Only one agent can win the call, whichever server process their click reaches
  def claim!(user)
    claimed = self.class.incoming.where(id: id, status: 'ringing', accepted_by_agent_id: [nil, user.id])
                  .update_all(accepted_by_agent_id: user.id, updated_at: Time.current) # rubocop:disable Rails/SkipsModelValidations
    reload
    claimed == 1
  end

  def release_claim!
    with_lock { update!(accepted_by_agent_id: nil) if status == 'ringing' }
  end

  def answered!
    changed = with_lock { status == 'ringing' && update!(status: 'in-progress', started_at: Time.current) }
    sync_message if changed
    changed
  end

  # Returns true only for the update that ended the call; repeats just complete the duration.
  def finish!(end_reason: nil, duration: nil, failed: false, agent: nil)
    ended = with_lock do
      self.duration_seconds = duration || duration_seconds || elapsed_seconds
      next save! && false if final?

      self.accepted_by_agent ||= agent
      update!(status: final_status(failed, end_reason), end_reason: end_reason, meta: meta.except('sdp_offer'))
    end
    sync_message
    ended
  end

  def dismiss!(user)
    with_lock do
      update!(ring_state: { 'user_ids' => ring_user_ids - [user.id],
                            'dismissed_user_ids' => ring_state['dismissed_user_ids'].to_a | [user.id] })
    end
    sync_message
  end

  def ring_user_ids
    ring_state['user_ids'].to_a
  end

  def push_event_data
    {
      id: id, provider_call_id: provider_call_id, provider: provider, status: status, direction: direction,
      duration_seconds: duration_seconds, end_reason: end_reason, transcript: transcript, recording_url: recording_url,
      accepted_by_agent_id: accepted_by_agent_id, accepted_by_agent_name: accepted_by_agent&.available_name
    }
  end

  def recording_url
    Rails.application.routes.url_helpers.url_for(recording) if recording.attached?
  end

  # Saving the message is what sends the new call state to every open dashboard
  def sync_message
    return if message.blank?

    message.association(:call).reset
    message.data = self.class.message_data(status, ring_state).merge('duration_seconds' => duration_seconds, 'recorded' => recording.attached?)
    message.save!
  end

  private

  def elapsed_seconds
    (Time.current - started_at).round if started_at.present?
  end

  def final_status(failed, end_reason)
    return 'completed' if started_at.present? || duration_seconds.to_i.positive?
    return 'rejected' if end_reason == 'contact_rejected'

    outgoing? && failed ? 'failed' : 'no-answer'
  end
end
