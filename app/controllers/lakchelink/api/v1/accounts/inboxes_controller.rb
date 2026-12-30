module Lakchelink::Api::V1::Accounts::InboxesController
  def enable_whatsapp_calling
    change_calling { @inbox.channel.enable_voice_calling! }
  end

  def disable_whatsapp_calling
    change_calling { @inbox.channel.disable_voice_calling! }
  end

  def set_inbound_calls
    save_calling_config('inbound_calls_enabled' => boolean_param(:inbound_calls_enabled))
  end

  def set_call_recording
    save_calling_config('recording_enabled' => boolean_param(:recording_enabled))
  end

  def set_whatsapp_callback_permission
    enabled = boolean_param(:enabled)
    change_calling do
      Lakchelink::Calls::MetaClient.new(@inbox.channel).update_settings(callback_permission_status: enabled ? 'ENABLED' : 'DISABLED')
      store_calling_config('callback_permission_enabled' => enabled)
    end
  end

  private

  def save_calling_config(values)
    change_calling { store_calling_config(values) }
  end

  # validate: false skips the remote credential check, which has nothing to do with these switches
  def store_calling_config(values)
    channel = @inbox.channel
    channel.provider_config = channel.provider_config.merge(values)
    channel.save!(validate: false)
  end

  def change_calling
    return render_could_not_create_error('Calls need a WhatsApp Cloud inbox') unless @inbox.channel.try(:voice_calling_supported?)

    yield
    head :ok
  rescue StandardError => e
    Rails.logger.warn("[WHATSAPP CALL] Settings change failed for inbox #{@inbox.id}: #{e.message}")
    render json: { message: e.message }, status: :unprocessable_entity
  end

  def boolean_param(key)
    ActiveModel::Type::Boolean.new.cast(params.require(key).to_s)
  end
end
