module Lakchelink::Channel::Whatsapp
  # Off until an admin turns it on: callers must be told before they are recorded
  def recording_enabled?
    provider_config['recording_enabled'] == true
  end

  def transcription_enabled?
    false
  end
end
