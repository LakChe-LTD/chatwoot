require 'rails_helper'

RSpec.describe 'WhatsApp calls API', type: :request do
  let(:account) { create(:account) }
  let(:channel) { create(:channel_whatsapp, account: account, provider: 'whatsapp_cloud', sync_templates: false, validate_provider_config: false) }
  let(:inbox) { channel.inbox }
  let(:agent) { create(:user, account: account, role: :agent) }
  let(:other_agent) { create(:user, account: account, role: :agent) }
  let(:outsider) { create(:user, account: account, role: :agent) }
  let(:conversation) { create(:conversation, account: account, inbox: inbox, contact_inbox: contact_inbox, contact: contact_inbox.contact) }
  let(:contact_inbox) { create(:contact_inbox, inbox: inbox, source_id: '237670000001', contact: create(:contact, account: account)) }
  let(:client) do
    instance_double(Lakchelink::Calls::MetaClient, accept: {}, reject: {}, terminate: {}, connect: 'wacid.out', request_permission: 'wamid.p')
  end
  let(:base_url) { "/api/v1/accounts/#{account.id}/whatsapp_calls" }
  let(:incoming_call) do
    Lakchelink::Call.start!(conversation: conversation, sender: conversation.contact, provider_call_id: 'wacid.in', direction: :incoming,
                            ring_state: { 'user_ids' => [agent.id, other_agent.id] },
                            meta: { 'sdp_offer' => 'v=0 offer', 'recording_enabled' => false })
  end

  before do
    account.enable_features!('channel_voice')
    channel.provider_config = channel.provider_config.merge('calling_enabled' => true)
    channel.save!(validate: false)
    [agent, other_agent].each { |user| create(:inbox_member, inbox: inbox, user: user) }
    allow(Lakchelink::Calls::MetaClient).to receive(:new).and_return(client)
    allow(ActionCable.server).to receive(:broadcast)
  end

  def post_as(user, path, params = {})
    post "#{base_url}/#{path}", params: params, headers: user.create_new_auth_token, as: :json
  end

  def meta_error(code)
    Lakchelink::Calls::MetaClient::Error.new('WhatsApp said no', code)
  end

  it 'lets one agent answer and refuses the next' do
    post_as(agent, "#{incoming_call.id}/accept", sdp_answer: 'v=0 answer')
    expect(response).to have_http_status(:success)
    expect(incoming_call.reload).to have_attributes(status: 'in-progress', accepted_by_agent_id: agent.id)
    expect(conversation.reload.assignee).to eq(agent)

    post_as(other_agent, "#{incoming_call.id}/accept", sdp_answer: 'v=0 answer')
    expect(response).to have_http_status(:conflict)
    expect(client).to have_received(:accept).once
  end

  it 'gives the call back when WhatsApp refuses the answer' do
    allow(client).to receive(:accept).and_raise(meta_error(1))
    post_as(agent, "#{incoming_call.id}/accept", sdp_answer: 'v=0 answer')

    expect(response).to have_http_status(:unprocessable_entity)
    expect(incoming_call.reload).to have_attributes(status: 'ringing', accepted_by_agent_id: nil)
  end

  it 'keeps calls away from agents outside the inbox and from other accounts' do
    get "#{base_url}/#{incoming_call.id}", headers: outsider.create_new_auth_token
    expect(response).to have_http_status(:unauthorized)

    stranger = create(:user, account: create(:account), role: :administrator)
    get "/api/v1/accounts/#{stranger.accounts.first.id}/whatsapp_calls/#{incoming_call.id}", headers: stranger.create_new_auth_token
    expect(response).to have_http_status(:not_found)
  end

  it 'hides calls from an agent who was removed from the inbox' do
    incoming_call
    answered = Lakchelink::Call.start!(conversation: conversation, sender: agent, provider_call_id: 'wacid.old', direction: :outgoing,
                                       accepted_by_agent: agent)
    list = lambda do |params|
      get "/api/v1/accounts/#{account.id}/calls", params: params, headers: agent.create_new_auth_token
      response.parsed_body['payload'].pluck('call_id')
    end
    expect(list.call({})).to eq([answered.provider_call_id])
    expect(list.call({ status: 'ringing' })).to eq(['wacid.in'])

    inbox.inbox_members.find_by(user: agent).destroy!
    expect(list.call({})).to be_empty
    expect(list.call({ status: 'ringing' })).to be_empty
  end

  it 'stops ringing for an agent who dismissed the call' do
    post_as(agent, "#{incoming_call.id}/dismiss")
    expect(incoming_call.message.reload.content_attributes['data'])
      .to include('ring_user_ids' => [other_agent.id], 'dismissed_user_ids' => [agent.id])

    get "/api/v1/accounts/#{account.id}/calls", params: { status: 'ringing', direction: 'inbound' }, headers: other_agent.create_new_auth_token
    expect(response.parsed_body['payload'].pluck('call_id')).to eq(['wacid.in'])
    get "/api/v1/accounts/#{account.id}/calls", params: { status: 'ringing', direction: 'inbound' }, headers: agent.create_new_auth_token
    expect(response.parsed_body['payload']).to be_empty
  end

  it 'declines a ringing call' do
    post_as(agent, "#{incoming_call.id}/reject")
    expect(incoming_call.reload).to have_attributes(status: 'no-answer', end_reason: 'agent_rejected')
  end

  it 'ends a call once, only for the agent on it' do
    incoming_call.claim!(agent)
    incoming_call.answered!
    post_as(other_agent, "#{incoming_call.id}/terminate")
    expect(response).to have_http_status(:unauthorized)

    2.times { post_as(agent, "#{incoming_call.id}/terminate") }
    expect(response).to have_http_status(:success)
    expect(incoming_call.reload.status).to eq('completed')
    expect(client).to have_received(:terminate).once
  end

  it 'refuses recordings when recording is off' do
    incoming_call.claim!(agent)
    post_as(agent, "#{incoming_call.id}/upload_recording")
    expect(response).to have_http_status(:unprocessable_entity)
  end

  it 'starts a call to the customer' do
    post_as(agent, 'initiate', conversation_id: conversation.display_id, sdp_offer: 'v=0 offer')

    expect(client).to have_received(:connect).with('237670000001', 'v=0 offer')
    expect(response.parsed_body).to include('call_id' => 'wacid.out', 'conversation_id' => conversation.display_id, 'recording_enabled' => false)
    expect(Lakchelink::Call.last).to have_attributes(direction: 'outgoing', accepted_by_agent_id: agent.id)
  end

  it 'asks the customer for permission when WhatsApp requires it' do
    allow(client).to receive(:connect).and_raise(meta_error(138_006))
    post_as(agent, 'initiate', conversation_id: conversation.display_id, sdp_offer: 'v=0 offer')
    expect(response.parsed_body['error']).to include('message you first')

    create(:message, conversation: conversation, account: account, inbox: inbox, message_type: :incoming)
    post_as(agent, 'initiate', conversation_id: conversation.display_id, sdp_offer: 'v=0 offer')
    expect(response).to have_http_status(:unprocessable_entity)
    expect(response.parsed_body['status']).to eq('permission_requested')
    expect(conversation.messages.last.source_id).to eq('wamid.p')

    allow(client).to receive(:request_permission).and_raise(meta_error(138_009))
    post_as(agent, 'initiate', conversation_id: conversation.display_id, sdp_offer: 'v=0 offer')
    expect(response.parsed_body['status']).to eq('permission_pending')
  end

  it 'lets only administrators change the call settings' do
    url = "/api/v1/accounts/#{account.id}/inboxes/#{inbox.id}/set_call_recording"
    post url, params: { recording_enabled: true }, headers: agent.create_new_auth_token, as: :json
    expect(response).to have_http_status(:unauthorized)

    admin = create(:user, account: account, role: :administrator)
    post url, params: { recording_enabled: true }, headers: admin.create_new_auth_token, as: :json
    expect(response).to have_http_status(:success)
    expect(channel.reload.recording_enabled?).to be(true)
  end
end
