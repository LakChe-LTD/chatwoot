module Lakchelink::Webhooks::WhatsappEventsJob
  def self.prepended(base)
    # A ringing call cannot wait behind queued messages
    base.queue_as { Lakchelink::Webhooks::WhatsappEventsJob.call_event?(arguments.first) ? :critical : :low }
    base.retry_on(Lakchelink::Calls::WebhookService::UnknownCallError, wait: 1.second, attempts: 8) do |_job, error|
      Rails.logger.warn("[WHATSAPP CALL] Event for unknown call #{error.message}")
    end
  end

  def self.call_event?(params)
    value = params&.dig(:entry, 0, :changes, 0, :value) || {}
    value[:calls].present? || value.dig(:statuses, 0, :type) == 'call'
  end

  def process_events(channel, params, locked_sender_id = nil)
    value = params.dig(:entry, 0, :changes, 0, :value)
    call_event = Lakchelink::Webhooks::WhatsappEventsJob.call_event?(params)
    return Lakchelink::Calls::WebhookService.new(channel: channel, value: value).perform if call_event
    return Lakchelink::Calls::PermissionReplyService.new(inbox: channel.inbox, value: value).perform if permission_reply?(value)

    super
  end

  private

  def permission_reply?(value)
    Lakchelink::Calls::PermissionReplyService.reply(value).present?
  end

  # Same lock as the caller's messages, so a call and a message cannot both open a conversation
  def contact_sender_id(params)
    call = params.dig(:entry, 0, :changes, 0, :value, :calls, 0)
    return super if call.blank?

    call[:direction] == 'BUSINESS_INITIATED' ? nil : call[:from_user_id].presence || call[:from]
  end
end
