module Lakchelink::Whatsapp::Providers::WhatsappCloudService
  def update_calling_status(status)
    Lakchelink::Calls::MetaClient.new(whatsapp_channel).update_settings(status: status)
  end
end
