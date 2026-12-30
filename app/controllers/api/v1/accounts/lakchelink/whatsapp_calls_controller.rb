class Api::V1::Accounts::Lakchelink::WhatsappCallsController < Api::V1::Accounts::BaseController
  MAX_SDP_LENGTH = 20_000
  MESSAGE_FIRST_ERROR = 'The customer has to message you first, then you can ask to call them'.freeze
  RECORDING_TYPES = %w[audio/webm video/webm audio/ogg].freeze
  MAX_RECORDING_SIZE = 100.megabytes

  before_action :require_user
  before_action :set_call, except: [:initiate]
  before_action :require_call_owner, only: [:terminate, :upload_recording]

  def show
    render json: call_data.merge(sdp_offer: @call.meta['sdp_offer'], ice_servers: ::Lakchelink::Calls::Broadcaster::ICE_SERVERS)
  end

  def accept
    sdp_answer = sdp_param(:sdp_answer)
    return render_conflict unless @call.claim!(Current.user)

    begin
      client.accept(@call.provider_call_id, sdp_answer)
    rescue ::Lakchelink::Calls::MetaClient::Error => e
      @call.release_claim!
      return render_call_error(e)
    end
    return render_conflict unless @call.answered!

    broadcaster.accepted
    @call.conversation.update!(assignee: Current.user) if @call.conversation.assignee_id.blank?
    render json: call_data
  end

  def reject
    return render_conflict unless @call.incoming? && @call.status == 'ringing' && [nil, Current.user.id].include?(@call.accepted_by_agent_id)

    client.reject(@call.provider_call_id)
    broadcaster.ended if @call.finish!(end_reason: 'agent_rejected', agent: Current.user)
    render json: call_data
  rescue ::Lakchelink::Calls::MetaClient::Error => e
    render_call_error(e)
  end

  def dismiss
    @call.dismiss!(Current.user)
    head :ok
  end

  # Safe to repeat: the page also calls this while it closes
  def terminate
    return render json: call_data if @call.final?

    begin
      client.terminate(@call.provider_call_id)
    rescue ::Lakchelink::Calls::MetaClient::Error => e
      # The browser has already dropped the audio, so the call is over for both sides
      Rails.logger.warn("[WHATSAPP CALL] Terminate failed for call #{@call.id}: #{e.message}")
    end
    broadcaster.ended if @call.finish!
    render json: call_data
  end

  def upload_recording
    return render_could_not_create_error('Recording is turned off for this call') unless @call.meta['recording_enabled']

    file = params.require(:recording)
    return render_could_not_create_error('Unsupported recording') unless valid_recording?(file)

    @call.with_lock { @call.recording.attach(file) unless @call.recording.attached? }
    @call.sync_message
    render json: call_data
  end

  def initiate
    sdp_offer = sdp_param(:sdp_offer)
    @conversation = find_conversation
    authorize @conversation, :show?
    return render_could_not_create_error('Calls are not turned on for this inbox') unless whatsapp_channel.try(:voice_enabled?)

    start_call(sdp_offer)
    render json: call_data
  rescue ::Lakchelink::Calls::MetaClient::Error => e
    return request_permission if e.code == ::Lakchelink::Calls::MetaClient::NO_PERMISSION

    render_call_error(e)
  end

  private

  def require_user
    render_unauthorized('Only agents can take calls') unless Current.user.is_a?(User)
  end

  def set_call
    @call = ::Lakchelink::Call.whatsapp.find_by!(account_id: Current.account.id, id: params[:id])
    @conversation = @call.conversation
    authorize @conversation, :show?
  end

  def require_call_owner
    return if @call.accepted_by_agent_id == Current.user.id || Current.account_user.administrator?

    render_unauthorized('Only the agent on this call can do that')
  end

  def start_call(sdp_offer)
    recording_enabled = whatsapp_channel.recording_enabled?
    provider_call_id = client.connect(@conversation.contact_inbox.source_id, sdp_offer)
    @call = ::Lakchelink::Call.start!(
      conversation: @conversation, sender: Current.user, provider_call_id: provider_call_id, direction: :outgoing,
      accepted_by_agent: Current.user, meta: { 'recording_enabled' => recording_enabled }
    )
  end

  # WhatsApp lets a business call a customer only after the customer agrees, so ask in the conversation
  def request_permission
    return render_could_not_create_error(MESSAGE_FIRST_ERROR) unless @conversation.can_reply?

    body = whatsapp_channel.provider_config['call_permission_request_body'].presence ||
           I18n.t('conversations.messages.whatsapp.call_permission_request_body')
    message_id = client.request_permission(@conversation.contact_inbox.source_id, body)
    @conversation.messages.create!(account_id: Current.account.id, inbox_id: @conversation.inbox_id, message_type: :outgoing,
                                   sender: Current.user, content: body, source_id: message_id)
    render_permission_status('permission_requested')
  rescue ::Lakchelink::Calls::MetaClient::Error => e
    return render_permission_status('permission_pending') if e.code == ::Lakchelink::Calls::MetaClient::PERMISSION_REQUEST_LIMIT

    render_call_error(e)
  end

  def render_permission_status(status)
    render json: { status: status, conversation_id: @conversation.display_id }, status: :unprocessable_entity
  end

  def find_conversation
    return Current.account.conversations.find_by!(display_id: params[:conversation_id]) if params[:conversation_id].present?

    inbox = Current.account.inboxes.find(params.require(:inbox_id))
    authorize inbox, :show?
    contact_conversation(Current.account.contacts.find(params.require(:contact_id)), inbox)
  end

  def contact_conversation(contact, inbox)
    contact_inbox = ContactInboxBuilder.new(contact: contact, inbox: inbox).perform
    contact_inbox.conversations.where.not(status: :resolved).last ||
      Conversation.create!(account: Current.account, inbox: inbox, contact: contact, contact_inbox: contact_inbox, assignee: Current.user)
  end

  def sdp_param(key)
    sdp = params.require(key).to_s
    raise ActionController::ParameterMissing, key unless sdp.start_with?('v=0') && sdp.length <= MAX_SDP_LENGTH

    sdp
  end

  def valid_recording?(file)
    file.respond_to?(:tempfile) && file.size <= MAX_RECORDING_SIZE && RECORDING_TYPES.include?(Marcel::MimeType.for(file.tempfile))
  end

  def call_data
    {
      id: @call.id, call_id: @call.provider_call_id, status: @call.status, conversation_id: @conversation.display_id,
      recording_enabled: @call.meta['recording_enabled'] == true
    }
  end

  def whatsapp_channel
    @conversation.inbox.channel
  end

  def client
    ::Lakchelink::Calls::MetaClient.new(whatsapp_channel)
  end

  def broadcaster
    ::Lakchelink::Calls::Broadcaster.new(@call)
  end

  def render_conflict
    render json: { error: 'This call has already been answered or has ended' }, status: :conflict
  end

  def render_call_error(error)
    render json: { error: error.message }, status: :unprocessable_entity
  end
end
