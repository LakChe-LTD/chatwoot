module Lakchelink::Message
  def self.prepended(base)
    base.has_one :call, class_name: '::Lakchelink::Call', dependent: :destroy, inverse_of: :message
  end

  def push_event_data
    data = super
    data[:call] = call.push_event_data if voice_call? && call.present?
    data
  end
end
