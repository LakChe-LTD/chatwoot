# Saves a customer's answer to "may we call you?" on the contact, where the call button reads it.
class Lakchelink::Calls::PermissionReplyService
  pattr_initialize [:inbox!, :value!]

  def self.reply(value)
    value&.dig(:messages, 0, :interactive, :call_permission_reply)
  end

  def perform
    caller = Lakchelink::Calls::CallerResolver.for(inbox: inbox, sender: value.dig(:messages, 0), contacts: value[:contacts]).perform
    return if caller.conversation.blank? || !save_permission(caller.contact) || !accepted?

    caller.conversation.messages.create!(
      account_id: inbox.account_id, inbox_id: inbox.id, message_type: :activity,
      content: I18n.t('conversations.activity.whatsapp_call.permission_granted', contact_name: caller.contact.name)
    )
  end

  private

  def accepted?
    reply[:response] == 'accept'
  end

  def reply
    @reply ||= self.class.reply(value)
  end

  # False when WhatsApp repeats an answer already saved
  def save_permission(contact)
    contact.with_lock do
      permissions = contact.additional_attributes['whatsapp_call_permissions'].to_h
      updated = accepted? ? permissions.merge(inbox.id.to_s => permission) : permissions.except(inbox.id.to_s)
      next false if accepted? && updated == permissions

      contact.update!(additional_attributes: contact.additional_attributes.merge('whatsapp_call_permissions' => updated))
      true
    end
  end

  def permission
    expires_at = reply[:expiration_timestamp]
    { 'permanent' => reply[:is_permanent] == true, 'expires_at' => (Time.zone.at(expires_at.to_i).iso8601 if expires_at.present?) }
  end
end
