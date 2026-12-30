class Api::V1::Accounts::Lakchelink::CallsController < Api::V1::Accounts::BaseController
  RESULTS_PER_PAGE = 25
  DIRECTIONS = { 'inbound' => :incoming, 'outbound' => :outgoing }.freeze

  def index
    calls = filtered_calls.order(created_at: :desc).page(params[:page]).per(RESULTS_PER_PAGE)
    records = calls.includes(:conversation, :inbox, :recording_attachment, contact: :avatar_attachment, accepted_by_agent: :avatar_attachment)
    render json: {
      payload: records.map { |call| call_data(call) },
      meta: { count: calls.total_count, current_page: calls.current_page, total_pages: calls.total_pages }
    }
  end

  private

  def filtered_calls
    visible_calls.where(
      { status: params[:status], direction: DIRECTIONS[params[:direction]], accepted_by_agent_id: params[:agent_id],
        inbox_id: params[:inbox_id] }.compact_blank
    )
  end

  # The dashboard asks for ringing calls to restore its cards, so those are the ones ringing for this user.
  # Otherwise administrators see every call and agents see their own, as long as they still have access to the conversation.
  def visible_calls
    conversations = Conversations::PermissionFilterService.new(Current.account.conversations, Current.user, Current.account).perform
    calls = ::Lakchelink::Call.where(account_id: Current.account.id, conversation_id: conversations.select(:id))
    return calls.ringing_for(Current.user) if params[:status] == 'ringing'
    return calls if Current.account_user&.administrator?

    calls.where(accepted_by_agent_id: Current.user&.id || 0)
  end

  def call_data(call)
    {
      id: call.id, call_id: call.provider_call_id, provider: call.provider, status: call.status, direction: DIRECTIONS.key(call.direction.to_sym),
      created_at: call.created_at.to_i, duration_seconds: call.duration_seconds, end_reason: call.end_reason, message_id: call.message_id,
      recording_url: call.recording_url, transcript: call.transcript, **people(call),
      inbox: { id: call.inbox_id, name: call.inbox.name, channel_type: call.inbox.channel_type },
      conversation: { display_id: call.conversation.display_id }
    }
  end

  def people(call)
    { contact: person(call.contact)&.merge(phone_number: call.contact.phone_number), agent: person(call.accepted_by_agent) }
  end

  def person(record)
    record && { id: record.id, name: record.name, avatar: record.avatar_url }
  end
end
