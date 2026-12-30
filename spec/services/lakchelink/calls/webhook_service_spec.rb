require 'rails_helper'

RSpec.describe Lakchelink::Calls::WebhookService do
  let(:account) { create(:account) }
  let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:client) { instance_double(Lakchelink::Calls::MetaClient, reject: {}) }
  let(:events) { [] }
  let(:connect) do
    { id: 'wacid.1', from: '237670000001', to: '15550001111', event: 'connect', direction: 'USER_INITIATED',
      session: { sdp_type: 'offer', sdp: "v=0\r\n" } }
  end

  before do
    account.enable_features!('channel_voice')
    channel.provider_config = channel.provider_config.merge('calling_enabled' => true)
    channel.save!(validate: false)
    create(:inbox_member, inbox: inbox, user: agent)
    allow(OnlineStatusTracker).to receive(:get_available_users).and_return({ agent.id.to_s => 'online' })
    allow(Lakchelink::Calls::MetaClient).to receive(:new).and_return(client)
    allow(ActionCable.server).to receive(:broadcast) { |stream, payload| events << [stream, payload[:event], payload[:data]] }
  end

  def receive_event(*calls, statuses: [])
    value = { contacts: [{ wa_id: '237670000001', profile: { name: 'Awa' } }], calls: calls, statuses: statuses }
    described_class.new(channel: channel.reload, value: value).perform
  end

  def call
    Lakchelink::Call.find_by(provider_call_id: 'wacid.1')
  end

  def event_names
    events.map(&:second).grep(/voice_call/)
  end

  def start_outgoing
    contact = create(:contact, account: account, phone_number: '+237670000001')
    contact_inbox = create(:contact_inbox, contact: contact, inbox: inbox, source_id: '237670000001')
    conversation = create(:conversation, account: account, inbox: inbox, contact: contact, contact_inbox: contact_inbox)
    Lakchelink::Call.start!(conversation: conversation, sender: agent, provider_call_id: 'wacid.1', direction: :outgoing, accepted_by_agent: agent)
  end

  it 'rings the online agents of the inbox and shows the call in the conversation' do
    receive_event(connect)

    expect(call).to have_attributes(status: 'ringing', direction: 'incoming', ring_user_ids: [agent.id])
    expect(call.message).to have_attributes(content_type: 'voice_call', message_type: 'incoming', sender: call.contact)
    expect(call.message.push_event_data[:call]).to include(provider_call_id: 'wacid.1', provider: 'whatsapp', direction: 'incoming')
    stream, _, data = events.find { |event| event[1] == 'voice_call.incoming' }
    expect(stream).to eq(agent.pubsub_token)
    expect(data).to include(call_id: 'wacid.1', sdp_offer: "v=0\r\n", conversation_id: call.conversation.display_id)
  end

  it 'does not ring agents who turned calls off' do
    agent.account_users.first.update!(accepts_calls: false)
    receive_event(connect)
    receive_event(connect.merge(event: 'terminate', status: 'COMPLETED'))

    expect(event_names).not_to include('voice_call.incoming')
    expect(call).to have_attributes(status: 'no-answer', end_reason: 'no_agents_available')
  end

  it 'ignores repeated events' do
    2.times { receive_event(connect) }
    2.times { receive_event(connect.merge(event: 'terminate', status: 'COMPLETED')) }

    expect(Lakchelink::Call.where(provider_call_id: 'wacid.1').count).to eq(1)
    expect(event_names).to eq(['voice_call.incoming', 'voice_call.ended'])
  end

  it 'does not ring when the end of the call arrives before its start' do
    receive_event(connect.except(:session).merge(event: 'terminate', status: 'COMPLETED'))
    receive_event(connect)

    expect(call).to have_attributes(status: 'no-answer', end_reason: nil)
    expect(event_names).to eq(['voice_call.ended'])
  end

  it 'sends the missed-call message once when it is turned on' do
    channel.provider_config = channel.provider_config.merge('missed_call_message_enabled' => true, 'missed_call_message' => 'We missed you')
    channel.save!(validate: false)
    receive_event(connect)
    2.times { receive_event(connect.merge(event: 'terminate', status: 'COMPLETED')) }

    expect(call.conversation.messages.template.pluck(:content)).to eq(['We missed you'])
  end

  it 'declines the call when the inbox does not take incoming calls' do
    channel.provider_config = channel.provider_config.merge('inbound_calls_enabled' => false)
    channel.save!(validate: false)
    receive_event(connect)

    expect(client).to have_received(:reject).with('wacid.1')
    expect(call.status).to eq('no-answer')
  end

  it 'declines calls from blocked contacts without keeping a record' do
    create(:contact_inbox, inbox: inbox, source_id: '237670000001', contact: create(:contact, account: account, blocked: true))
    receive_event(connect)

    expect(client).to have_received(:reject).with('wacid.1')
    expect(call).to be_nil
  end

  it 'follows an outgoing call from connection to the end' do
    start_outgoing
    outgoing = { id: 'wacid.1', direction: 'BUSINESS_INITIATED' }
    receive_event(outgoing.merge(event: 'connect', session: { sdp_type: 'answer', sdp: 'v=0 answer' }))
    receive_event(statuses: [{ id: 'wacid.1', type: 'call', status: 'ACCEPTED' }])
    expect(call.status).to eq('in-progress')
    receive_event(outgoing.merge(event: 'terminate', status: 'COMPLETED', duration: 42))

    expect(event_names).to eq(['voice_call.outbound_connected', 'voice_call.outbound_accepted', 'voice_call.ended'])
    expect(call).to have_attributes(status: 'completed', duration_seconds: 42)
  end

  it 'marks an outgoing call the customer declined' do
    start_outgoing
    receive_event(statuses: [{ id: 'wacid.1', type: 'call', status: 'REJECTED' }])

    expect(call).to have_attributes(status: 'rejected', end_reason: 'contact_rejected')
  end

  it 'asks for a retry when an outgoing call is not saved yet' do
    expect { receive_event({ id: 'wacid.9', direction: 'BUSINESS_INITIATED', event: 'connect' }) }.to raise_error(described_class::UnknownCallError)
  end

  describe 'permission replies' do
    def reply(answer)
      value = { contacts: [{ wa_id: '237670000001', profile: { name: 'Awa' } }],
                messages: [{ id: 'wamid.1', from: '237670000001', type: 'interactive',
                             interactive: { type: 'call_permission_reply', call_permission_reply: answer } }] }
      payload = { object: 'whatsapp_business_account',
                  entry: [{ changes: [{ field: 'messages', value: value.merge(metadata: {
                                                                                phone_number_id: channel.provider_config['phone_number_id'],
                                                                                display_phone_number: channel.phone_number.delete('+')
                                                                              }) }] }] }
      Webhooks::WhatsappEventsJob.perform_now(payload.with_indifferent_access)
    end

    it 'saves and removes the permission on the contact' do
      2.times { reply(response: 'accept', is_permanent: false, expiration_timestamp: 1_900_000_000) }
      contact = inbox.contact_inboxes.find_by(source_id: '237670000001').contact
      expect(contact.additional_attributes['whatsapp_call_permissions'][inbox.id.to_s])
        .to eq('permanent' => false, 'expires_at' => Time.zone.at(1_900_000_000).iso8601)
      expect(contact.conversations.last.messages.activity.where('content LIKE ?', '%call permission%').count).to eq(1)

      reply(response: 'reject')
      expect(contact.reload.additional_attributes['whatsapp_call_permissions']).to eq({})
    end
  end

  it 'puts call events ahead of queued messages' do
    queue = ->(value) { Webhooks::WhatsappEventsJob.new({ entry: [{ changes: [{ value: value }] }] }).queue_name }

    expect(queue.call({ calls: [connect] })).to eq('critical')
    expect(queue.call({ statuses: [{ type: 'call' }] })).to eq('critical')
    expect(queue.call({ messages: [{}] })).to eq('low')
  end
end
