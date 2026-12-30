# Finds or creates the contact and conversation of a caller with the same identity rules as a WhatsApp message.
class Lakchelink::Calls::CallerResolver < Whatsapp::IncomingMessageWhatsappCloudService
  attr_reader :contact, :conversation

  def self.for(inbox:, sender:, contacts:)
    payload = { contacts: contacts.presence || [{ wa_id: sender[:from], user_id: sender[:from_user_id] }], messages: [sender] }
    new(inbox: inbox, params: { entry: [{ changes: [{ value: payload }] }] }.with_indifferent_access)
  end

  def perform
    processed_params
    set_contact
    set_conversation if contact.present? && !contact.blocked?
    self
  end
end
