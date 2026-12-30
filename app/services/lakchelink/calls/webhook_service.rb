# Follows the call events WhatsApp sends. They can be repeated and can arrive out of order.
class Lakchelink::Calls::WebhookService
  # An outgoing call's events can arrive before the request that started it has saved the call
  class UnknownCallError < StandardError; end

  pattr_initialize [:channel!, :value!]

  def perform
    Array(value[:calls]).each { |event| process_event(event) }
    Array(value[:statuses]).each { |status| process_status(status) }
  end

  private

  delegate :inbox, to: :channel

  def process_event(event)
    call = find_call(event[:id])
    return process_new_call(event) if call.blank?

    case event[:event]
    when 'connect' then connect_outgoing(call, event)
    when 'terminate' then terminate(call, event)
    end
  end

  def process_new_call(event)
    raise UnknownCallError, event[:id] if event[:direction] == 'BUSINESS_INITIATED'
    return unless channel.voice_enabled?

    case event[:event]
    when 'connect' then ring(event)
    when 'terminate' then terminate(start_incoming(event, []), event)
    end
  end

  def process_status(status)
    return unless status[:type] == 'call'

    call = find_call(status[:id]) || raise(UnknownCallError, status[:id])
    case status[:status]
    when 'ACCEPTED' then Lakchelink::Calls::Broadcaster.new(call).outbound_accepted if call.answered!
    when 'REJECTED' then finish(call, end_reason: 'contact_rejected')
    end
  end

  def ring(event)
    call = start_incoming(event, channel.inbound_calls_enabled? ? available_agent_ids : [])
    return client.reject(event[:id]) if call.blank?

    unless channel.inbound_calls_enabled?
      client.reject(event[:id])
      return finish(call)
    end
    Lakchelink::Calls::Broadcaster.new(call).incoming
  end

  def connect_outgoing(call, event)
    sdp_answer = event.dig(:session, :sdp)
    Lakchelink::Calls::Broadcaster.new(call).outbound_connected(sdp_answer) if call.outgoing? && !call.final? && sdp_answer.present?
  end

  def terminate(call, event)
    return if call.blank?

    # The offer is only there when the call rang here; without it the caller hung up before we heard of the call
    nobody_rung = call.incoming? && call.meta['sdp_offer'].present? && call.ring_state.values.all?(&:blank?)
    end_reason = 'no_agents_available' if nobody_rung
    finish(call, end_reason: end_reason, duration: event[:duration]&.to_i, failed: event[:status] == 'FAILED')
  end

  def finish(call, **)
    return unless call.finish!(**)

    Lakchelink::Calls::Broadcaster.new(call).ended
    send_missed_call_message(call)
  end

  def start_incoming(event, ring_user_ids)
    sender = { id: event[:id], from: event[:from], from_user_id: event[:from_user_id] }
    caller = Lakchelink::Calls::CallerResolver.for(inbox: inbox, sender: sender, contacts: value[:contacts]).perform
    return if caller.conversation.blank?

    Lakchelink::Call.start!(
      conversation: caller.conversation, sender: caller.contact, provider_call_id: event[:id], direction: :incoming,
      ring_state: { 'user_ids' => ring_user_ids },
      meta: { 'sdp_offer' => event.dig(:session, :sdp), 'recording_enabled' => channel.recording_enabled? }
    )
  end

  # Members of the inbox who are online, take calls and are not already on one
  def available_agent_ids
    online = OnlineStatusTracker.get_available_users(channel.account_id).select { |_, status| status == 'online' }.keys.map(&:to_i)
    busy = Lakchelink::Call.where(account_id: channel.account_id, status: 'in-progress', started_at: 4.hours.ago..).pluck(:accepted_by_agent_id)
    channel.account.account_users.where(user_id: (inbox.member_ids & online) - busy, accepts_calls: true).pluck(:user_id)
  end

  def send_missed_call_message(call)
    config = channel.provider_config
    return unless call.incoming? && call.status == 'no-answer' && config['missed_call_message_enabled'] == true

    call.conversation.messages.create!(
      account_id: call.account_id, inbox_id: call.inbox_id, message_type: :template, additional_attributes: { missed_call_message: true },
      content: config['missed_call_message'].presence || I18n.t('inbox.missed_call_message.default')
    )
  end

  def find_call(provider_call_id)
    Lakchelink::Call.whatsapp.find_by(inbox_id: inbox.id, provider_call_id: provider_call_id)
  end

  def client
    Lakchelink::Calls::MetaClient.new(channel)
  end
end
