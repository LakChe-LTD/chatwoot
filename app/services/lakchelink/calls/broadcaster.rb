# Live call events for the dashboard, sent without a queue because the caller is waiting.
class Lakchelink::Calls::Broadcaster
  # WhatsApp's media servers are public, so finding the browser's own address is enough
  ICE_SERVERS = [{ urls: 'stun:stun.l.google.com:19302' }].freeze

  pattr_initialize :call

  def incoming
    contact = call.contact
    data = {
      conversation_id: call.conversation.display_id, inbox_id: call.inbox_id, sdp_offer: call.meta['sdp_offer'], ice_servers: ICE_SERVERS,
      recording_enabled: call.meta['recording_enabled'],
      caller: { name: contact.name, phone: contact.phone_number, avatar: contact.avatar_url, additionalAttributes: {} }
    }
    to_users(call.ring_user_ids, 'voice_call.incoming', data)
  end

  def accepted
    to_account('voice_call.accepted')
  end

  def ended
    to_account('voice_call.ended')
  end

  def outbound_connected(sdp_answer)
    to_users([call.accepted_by_agent_id], 'voice_call.outbound_connected', sdp_answer: sdp_answer)
  end

  def outbound_accepted
    to_users([call.accepted_by_agent_id], 'voice_call.outbound_accepted')
  end

  private

  def to_account(event)
    send_event("account_#{call.account_id}", event)
  end

  def to_users(user_ids, event, data = {})
    User.where(id: user_ids).pluck(:pubsub_token).each { |token| send_event(token, event, data) }
  end

  def send_event(stream, event, data = {})
    ActionCable.server.broadcast(
      stream, { event: event, data: { account_id: call.account_id, id: call.id, call_id: call.provider_call_id, provider: call.provider, **data } }
    )
  end
end
